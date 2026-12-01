/**
 * Tests for ClaudeMcpQueryTool: the leak matrix (refusals), allowed analysis queries, the output check,
 * LIMIT clamps, paging and the fail-closed block list.
 * Uses standard objects only, so the tests pass in any org that has the default block-list rows.
 * No record DML: the output check uses in-memory records, so org automation cannot affect these tests.
 * Leak cases run as a new non-admin user (System.runAs), to match how Claude users call the tool.
 */
@IsTest
private class ClaudeMcpQueryToolTest {

    private static ClaudeMcpQueryTool.Result run(String soql) {
        ClaudeMcpQueryTool.Request request = new ClaudeMcpQueryTool.Request();
        request.soql = soql;
        return ClaudeMcpQueryTool.queryRecords(new List<ClaudeMcpQueryTool.Request>{ request })[0];
    }

    /** A new active user on the Standard User profile (or another non-admin standard profile). */
    private static User nonAdmin() {
        List<Profile> profiles = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        if (profiles.isEmpty()) {
            profiles = [
                SELECT Id FROM Profile
                WHERE UserType = 'Standard' AND PermissionsModifyAllData = false AND PermissionsViewAllData = false
                LIMIT 1
            ];
        }
        Assert.isFalse(profiles.isEmpty(), 'Test needs a non-admin Salesforce profile');
        String unique = EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(12);
        User user = new User(
            ProfileId = profiles[0].Id, LastName = 'Claude MCP Test', Alias = 'cmcptest',
            Username = 'cmcp.' + unique + '@example.com', Email = 'cmcp.' + unique + '@example.com',
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        insert user;
        return user;
    }

    private static void assertRefused(List<String> queries, String expectedText) {
        for (String soql : queries) {
            ClaudeMcpQueryTool.Result result = run(soql);
            Assert.isFalse(result.success, 'Must be refused: ' + soql);
            Assert.isNull(result.json, 'No records may be returned: ' + soql);
            if (expectedText != null) {
                Assert.isTrue(result.message.contains(expectedText), 'Unexpected message for ' + soql + ': ' + result.message);
            }
        }
    }

    private static void assertAllowed(List<String> queries) {
        for (String soql : queries) {
            ClaudeMcpQueryTool.Result result = run(soql);
            Assert.isTrue(result.success, 'Must be allowed: ' + soql + ' → ' + result.message);
        }
    }

    // ─── Leak matrix (refusals) ──────────────────────────────────────────

    @IsTest
    static void shouldRefuse_WhenRootObjectIsBlocked() {
        System.runAs(nonAdmin()) {
            Test.startTest();
            assertRefused(new List<String>{
                'SELECT Subject FROM Task', 'select subject from task', 'SELECT t.Subject FROM Task t',
                'SELECT Id FROM Event', 'SELECT Id FROM EmailMessage', 'SELECT Id FROM AcceptedEventRelation',
                'SELECT Id FROM EventRelation', 'SELECT Id FROM ContentVersion', 'SELECT Id FROM ContentDocument',
                'SELECT Id FROM Note', 'SELECT Id FROM Attachment', 'SELECT Id FROM OpportunityFeed', 'SELECT Id FROM FeedItem',
                'SELECT Name, COUNT(Id) c FROM RecentlyViewed GROUP BY Name', 'SELECT Id FROM ContentVersionHistory'
            }, ClaudeMcpQueryTool.REFUSED);
            Test.stopTest();
        }
    }

    @IsTest
    static void shouldRefuse_WhenChildSubqueryIsBlocked() {
        System.runAs(nonAdmin()) {
            Test.startTest();
            assertRefused(new List<String>{
                'SELECT Id, (SELECT Subject FROM Tasks) FROM Account', 'SELECT Id, (SELECT Id FROM Events) FROM Account',
                'SELECT Id, (SELECT Id FROM Emails) FROM Account', 'SELECT Id, (SELECT Id FROM ActivityHistories) FROM Account',
                'SELECT Id, (SELECT Id FROM OpenActivities) FROM Account', 'SELECT Id, (SELECT Id FROM Feeds) FROM Account',
                'SELECT Id, (SELECT Title FROM AttachedContentDocuments) FROM Account', 'SELECT Id, (SELECT Id FROM Notes) FROM Account',
                'SELECT Id, (SELECT Id FROM CombinedAttachments) FROM Account', 'SELECT Id, (SELECT Id FROM NotesAndAttachments) FROM Account'
            }, ClaudeMcpQueryTool.REFUSED);
            Test.stopTest();
        }
    }

    @IsTest
    static void shouldRefuse_WhenSemiJoinReachesBlockedObject() {
        System.runAs(nonAdmin()) {
            Test.startTest();
            assertRefused(new List<String>{
                'SELECT Name FROM Opportunity WHERE Id IN (SELECT RelatedToId FROM EmailMessage)',
                'SELECT Name FROM Opportunity WHERE Id NOT IN (SELECT RelatedToId FROM EmailMessage)',
                'SELECT COUNT(Id) c FROM Account WHERE Name != \'\\\\\' AND Id IN (SELECT RelatedToId FROM EmailMessage) AND Name != \'\\\\\'',
                'SELECT COUNT(Id) c FROM Account WHERE Name != \'\\\\\\\'\' AND Id IN (SELECT RelatedToId FROM EmailMessage)',
                'SELECT Id FROM Opportunity WHERE Id IN (SELECT OpportunityId FROM OpportunityContactRole WHERE ContactId IN (SELECT WhoId FROM Task))'
            }, ClaudeMcpQueryTool.REFUSED);
            Test.stopTest();
        }
    }

    @IsTest
    static void shouldRefuse_WhenParentPathReachesBlockedObject() {
        System.runAs(nonAdmin()) {
            Test.startTest();
            assertRefused(new List<String>{
                'SELECT LinkedEntity.Name FROM ContentDocumentLink WHERE LinkedEntityId IN (SELECT Id FROM Opportunity)',
                'SELECT Parent.Subject FROM TaskFeed Parent',
                'SELECT Id, ContentDocument.LatestPublishedVersion.Title FROM ContentDocumentLink WHERE LinkedEntityId IN (SELECT Id FROM Opportunity)'
            }, ClaudeMcpQueryTool.REFUSED);
            Test.stopTest();
        }
    }

    @IsTest
    static void shouldRefuse_WhenSyntaxIsNotAllowed() {
        System.runAs(nonAdmin()) {
            Test.startTest();
            assertRefused(new List<String>{
                'SELECT TYPEOF Owner WHEN User THEN Name END FROM Opportunity', 'SELECT Id FROM Account FOR\n\tUPDATE',
                'SELECT Id FROM Account FOR VIEW', 'SELECT FIELDS(ALL) FROM Account LIMIT 200', 'SELECT Id FROM Account WITH SYSTEM_MODE',
                'SELECT Id FROM Account; SELECT Id FROM Task', 'SELECT Id FROM Account /* x */', 'SELECT Id FROM Account WHERE Name = :x',
                'SELECT Id FROM Account ALL ROWS', 'SELECT Id FROM NoSuchObject__c', 'SELECT Id, (SELECT Id FROM NoSuchRel__r) FROM Account',
                'SELECT NoSuchField__c FROM Account', 'SELECT Id FROM Account WHERE Name = \'open', 'SELECT Id FROM Account LIMIT 5 WHERE Name = \'x\'',
                'SELECT DISTANCE(BillingAddress, GEOLOCATION(1,1), \'mi\') FROM Account', 'SELECT Id FROM Account)', '   ',
                'SELECT Id FROM Account WHERE Name = "x"', 'SELECT Id FROM Account a WHERE Name = \'' + 'x'.repeat(10001) + '\''
            }, 'Refused:');
            assertRefused(new List<String>{ 'SELECT COUNT() FROM Opportunity' }, 'COUNT(Id)');
            Test.stopTest();
        }
    }

    // ─── Allowed analysis ────────────────────────────────────────────────

    @IsTest
    static void shouldAllow_WhenQueryReadsCrmData() {
        System.runAs(nonAdmin()) {
            Test.startTest();
            assertAllowed(new List<String>{
                'SELECT Name, Amount, StageName FROM Opportunity WHERE IsClosed = false',
                'SELECT Name FROM Account WHERE Name = \'x FROM Task\'', 'SELECT Id FROM Account WHERE Name = \'a\\\'b\'',
                'SELECT StageName, COUNT(Id) FROM Opportunity GROUP BY ROLLUP(StageName)', 'SELECT Owner.Email FROM Lead',
                'SELECT a.Name FROM Account a', 'SELECT Owner.Name FROM Opportunity AS Owner',
                'SELECT CALENDAR_YEAR(CloseDate) y, SUM(Amount) s FROM Opportunity WHERE CloseDate >= 2025-01-01 GROUP BY CALENDAR_YEAR(CloseDate) HAVING SUM(Amount) > 0',
                'SELECT Id, Name, (SELECT Name FROM Contacts) FROM Account WHERE CreatedDate = LAST_N_DAYS:30 ORDER BY Name DESC NULLS LAST LIMIT 5 OFFSET 1',
                'SELECT Id FROM Opportunity WHERE AccountId IN (SELECT AccountId FROM Contact WHERE Email LIKE \'%a%\') AND StageName IN (\'A\',\'B\')',
                'SELECT toLabel(StageName), FORMAT(Amount) FROM Opportunity', 'SELECT Id FROM Account USING SCOPE Mine',
                'SELECT Id, (SELECT Field FROM Histories) FROM Account', 'SELECT Id FROM Opportunity WHERE CreatedDate > 2025-01-01T00:00:00Z AND Amount > -5'
            });
            Test.stopTest();
        }
    }

    @IsTest
    static void shouldAllowSchemaQuery_WhenRunAsNonAdmin() {
        String soql = 'SELECT QualifiedApiName, DataType FROM FieldDefinition WHERE EntityDefinition.QualifiedApiName = \'Opportunity\'';
        Integer fieldCount = [SELECT QualifiedApiName FROM FieldDefinition WHERE EntityDefinition.QualifiedApiName = 'Opportunity'].size();
        System.runAs(nonAdmin()) {
            Test.startTest();
            ClaudeMcpQueryTool.Result result = run(soql);
            Test.stopTest();
            Assert.isTrue(result.success, 'Schema discovery must work for non-admins: ' + result.message);
            // USER_MODE: the user sees only the fields their field-level security allows, so <= the admin count
            Assert.isTrue(result.returned > 0 && result.returned <= Math.min(fieldCount, ClaudeMcpQueryTool.MAX_ROWS), 'Rows: ' + result.returned);
            Assert.isTrue(!result.moreRows || result.returned == ClaudeMcpQueryTool.MAX_ROWS, 'moreRows only at the cap');
            if (result.moreRows) {
                Assert.isTrue(result.message.contains('Add filters'), 'No Id paging hint for all-zero Ids: ' + result.message);
            }
        }
    }

    @IsTest
    static void shouldCapRowsAndGivePagingHint_WhenMoreRowsMatch() {
        List<SObject> rows = new List<SObject>();
        for (Integer i = 0; i < ClaudeMcpQueryTool.MAX_ROWS + 1; i++) {
            rows.add(new Account(Id = '001000000000' + String.valueOf(i).leftPad(3, '0'), Name = 'Row ' + i));
        }
        ClaudeMcpQueryTool.Result result = new ClaudeMcpQueryTool.Result();
        Test.startTest();
        ClaudeMcpQueryTool.writeRows(result, rows);
        Test.stopTest();
        Assert.isTrue(result.success, 'Rows are written: ' + result.message);
        Assert.areEqual(ClaudeMcpQueryTool.MAX_ROWS, result.returned, 'Rows are capped at 200');
        Assert.isTrue(result.moreRows, 'moreRows is true above the cap');
        Assert.isTrue(result.message.contains('WHERE Id > \'001000000000199'), 'Paging hint with the last Id: ' + result.message);
        Assert.isTrue(result.json.startsWith('['), 'Records JSON is an array');
    }

    // ─── Query rewrite ───────────────────────────────────────────────────

    @IsTest
    static void shouldClampLimits_WhenLimitMissingOrTooHigh() {
        Test.startTest();
        String noLimit = ClaudeMcpQueryTool.guardedSoql('SELECT Id FROM Account');
        String high = ClaudeMcpQueryTool.guardedSoql('SELECT Id FROM Account LIMIT 50000');
        String huge = ClaudeMcpQueryTool.guardedSoql('SELECT Id FROM Account LIMIT 99999999999');
        String withOffset = ClaudeMcpQueryTool.guardedSoql('SELECT Id, (SELECT Id FROM Contacts) FROM Account OFFSET 5');
        String small = ClaudeMcpQueryTool.guardedSoql('SELECT Id FROM Account LIMIT 10');
        Test.stopTest();
        Assert.areEqual('SELECT Id FROM Account LIMIT 201', noLimit, 'Missing LIMIT gets 201');
        Assert.areEqual('SELECT Id FROM Account LIMIT 201', high, 'High LIMIT is clamped');
        Assert.areEqual('SELECT Id FROM Account LIMIT 201', huge, 'Oversized number is clamped');
        Assert.areEqual('SELECT Id , ( SELECT Id FROM Contacts LIMIT 50 ) FROM Account LIMIT 201 OFFSET 5', withOffset, 'Child LIMIT 50; top LIMIT before OFFSET');
        Assert.areEqual('SELECT Id FROM Account LIMIT 10', small, 'Small LIMIT is kept');
    }

    @IsTest
    static void shouldNotAddLimit_WhenAggregateHasNoGroupBy() {
        Test.startTest();
        String count = ClaudeMcpQueryTool.guardedSoql('SELECT COUNT(Id) c FROM Account');
        String grouped = ClaudeMcpQueryTool.guardedSoql('SELECT StageName, COUNT(Id) FROM Opportunity GROUP BY StageName');
        ClaudeMcpQueryTool.Result result = run('SELECT COUNT(Id) c FROM Opportunity WHERE IsClosed = false');
        ClaudeMcpQueryTool.Result withLimit = run('SELECT COUNT(Id) FROM Account LIMIT 5');
        Test.stopTest();
        Assert.areEqual('SELECT COUNT ( Id ) c FROM Account', count, 'A single-row aggregate gets no LIMIT');
        Assert.isTrue(grouped.endsWith('LIMIT 201'), 'A grouped aggregate keeps the LIMIT: ' + grouped);
        Assert.isTrue(result.success, 'COUNT(Id) without GROUP BY runs: ' + result.message);
        Assert.isFalse(withLimit.success, 'LIMIT on a single-row aggregate is refused, not thrown');
    }

    @IsTest
    static void shouldRefuse_WhenNestingIsTooDeep() {
        String soql = 'SELECT Id FROM Cases';
        for (Integer i = 0; i < 20; i++) {
            soql = 'SELECT Id, (' + soql + ') FROM Cases';
        }
        soql = 'SELECT Id, (' + soql + ') FROM Case';
        Test.startTest();
        ClaudeMcpQueryTool.Result result = run(soql);
        Test.stopTest();
        Assert.isFalse(result.success, 'Deep nesting is refused');
        Assert.isTrue(result.message.contains('too many nested'), result.message);
    }

    @IsTest
    static void shouldRefuse_WhenAliasOrValueIsMalformed() {
        Test.startTest();
        assertRefused(new List<String>{
            'SELECT COUNT(Id) Owner.Name FROM Opportunity', 'SELECT Id FROM Opportunity WHERE Amount > 5AND',
            'SELECT Id FROM Opportunity WHERE CloseDate > 2025-13', 'SELECT Id FROM Account a.b'
        }, 'Refused:');
        Test.stopTest();
    }

    @IsTest
    static void shouldBlockDetailAndDerivedObjects() {
        Test.startTest();
        // Always blocked by the code floor, in any org
        for (String name : new List<String>{ 'ActivityFieldHistory', 'TaskRelation', 'TaskWhoRelation', 'EventWhoRelation',
                'LookedUpFromActivity', 'EmailStatus' }) {
            Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude(name), name + ' is in the code floor');
        }
        // Default rows (files group) and the structural rule: a required lookup to a blocked object
        assertRefused(new List<String>{
            'SELECT Id, Body FROM Document', 'SELECT Id FROM ContentDocumentLink WHERE LinkedEntityId IN (SELECT Id FROM Account)',
            'SELECT Id, (SELECT Id, ShareType FROM ContentDocumentLinks) FROM Account',
            'SELECT Id FROM ContentDistribution WHERE Name LIKE \'%\''
        }, 'Refused:');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('ContentDistribution'), 'ContentDistribution requires a blocked ContentVersion');
        Test.stopTest();
    }

    @IsTest
    static void shouldBlockHistoryShareAndTag_WhenParentIsBlocked() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'Opportunity'),
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'Call_Note__c') };
        Test.startTest();
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('OpportunityFieldHistory'), 'FieldHistory of a blocked object');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('OpportunityHistory'), 'History of a blocked object');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('OpportunityShare'), 'Share of a blocked object');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('Call_Note__Share'), 'Share of a blocked custom object');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('Call_Note__Tag'), 'Tag of a blocked custom object');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('OpportunityLineItem'), 'Master-detail child of a blocked object');
        Assert.isFalse(ClaudeMcpQueryTool.isBlockedForClaude('AccountShare'), 'Share of an allowed object stays readable');
        Test.stopTest();
    }

    @IsTest
    static void shouldBlockChatterMessagesAndArchivedHistory() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'Call_Note__c') };
        Test.startTest();
        for (String name : new List<String>{ 'ChatterMessage', 'ChatterConversation', 'ChatterConversationMember',
                'FieldHistoryArchive', 'CollaborationGroupFeed' }) {
            Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude(name), name + ' must always be blocked');
        }
        Assert.isFalse(ClaudeMcpQueryTool.isBlockedForClaude('Account'), 'Account stays readable');
        Test.stopTest();
    }

    @IsTest
    static void shouldReturnSalesforceError_WhenGuardedQueryFailsToRun() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'Call_Note__c') };
        Test.startTest();
        ClaudeMcpQueryTool.Result result = run('SELECT Id FROM Account WHERE CreatedDate = 5');
        Test.stopTest();
        Assert.isFalse(result.success, 'A type mismatch must fail');
        Assert.isNull(result.json, 'No records on error');
        Assert.isFalse(result.message.startsWith('Refused'), 'The guard accepted it; Salesforce rejected it: ' + result.message);
    }

    @IsTest
    static void shouldBlockNamespaceFields_WhenPrefixIsBlocked() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'MyNs__') };
        Test.startTest();
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedFieldForClaude('myns__Call_Notes__c'), 'A field of a blocked namespace');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedFieldForClaude('MyNs__Engagement__r'), 'A relationship of a blocked namespace');
        Assert.isFalse(ClaudeMcpQueryTool.isBlockedFieldForClaude('Name'), 'Standard fields stay readable');
        Test.stopTest();
    }

    @IsTest
    static void shouldCheckPathAfterPolymorphicHop() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'UserRole') };
        Test.startTest();
        assertRefused(new List<String>{ 'SELECT Owner.UserRole.Name FROM Case' }, ClaudeMcpQueryTool.REFUSED);
        assertAllowed(new List<String>{ 'SELECT Owner.Name FROM Case' });
        Test.stopTest();
    }

    // ─── Output check (defence in depth) ─────────────────────────────────

    @IsTest
    static void shouldRefuseResult_WhenValueIsBlockedId() {
        ContentDocumentLink link = new ContentDocumentLink(LinkedEntityId = '00U000000000000');
        Test.startTest();
        try {
            ClaudeMcpQueryTool.checkRecords(new List<SObject>{ link });
            Assert.fail('An Event Id in the result must be refused');
        } catch (ClaudeMcpQueryTool.GuardException e) {
            Assert.areEqual(ClaudeMcpQueryTool.REFUSED, e.getMessage(), 'Refusal text');
        }
        Test.stopTest();
    }

    @IsTest
    static void shouldRefuseResult_WhenChildRowHoldsBlockedId() {
        Account parent = (Account) JSON.deserialize('{"attributes":{"type":"Account"},"Id":"001000000000000AAA",'
            + '"ContentDocumentLinks":{"totalSize":1,"done":true,"records":[{"attributes":{"type":"ContentDocumentLink"},'
            + '"LinkedEntityId":"02s000000000000AAA"}]}}', Account.class);
        Test.startTest();
        try {
            ClaudeMcpQueryTool.checkRecords(new List<SObject>{ parent });
            Assert.fail('An EmailMessage Id in a child row must be refused');
        } catch (ClaudeMcpQueryTool.GuardException e) {
            Assert.areEqual(ClaudeMcpQueryTool.REFUSED, e.getMessage(), 'Refusal text');
        }
        Test.stopTest();
    }

    @IsTest
    static void shouldPassResult_WhenIdsAreAllowedOrUnknown() {
        Account parent = (Account) JSON.deserialize('{"attributes":{"type":"Account"},"Id":"001000000000000AAA",'
            + '"Owner":{"attributes":{"type":"User"},"Id":"005000000000000AAA"},"Description":"000000000000000AAA",'
            + '"Contacts":{"totalSize":1,"done":true,"records":[{"attributes":{"type":"Contact"},"Id":"003000000000000AAA"}]}}', Account.class);
        Test.startTest();
        ClaudeMcpQueryTool.checkRecords(new List<SObject>{ parent });
        Test.stopTest();
        Assert.isNotNull(parent.Id, 'Allowed records pass the output check without an exception');
    }

    // ─── Block list ──────────────────────────────────────────────────────

    @IsTest
    static void shouldRefuseEverything_WhenBlockListIsEmpty() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>();
        Test.startTest();
        ClaudeMcpQueryTool.Result result = run('SELECT Id FROM Account');
        Test.stopTest();
        Assert.isFalse(result.success, 'Empty block list must refuse every query');
        Assert.areEqual(ClaudeMcpQueryTool.NO_BLOCK_LIST, result.message, 'Block-list message');
    }

    @IsTest
    static void shouldKeepCodeFloor_WhenOnlyUnrelatedRowsExist() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'Campaign'),
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = ' ') };
        Test.startTest();
        ClaudeMcpQueryTool.Result task = run('SELECT Id FROM Task');
        ClaudeMcpQueryTool.Result email = run('SELECT Id FROM EmailMessage');
        ClaudeMcpQueryTool.Result campaign = run('SELECT Id FROM Campaign');
        ClaudeMcpQueryTool.Result account = run('SELECT Id FROM Account');
        Test.stopTest();
        Assert.isFalse(task.success, 'Task is in the code floor');
        Assert.isFalse(email.success, 'EmailMessage is in the code floor');
        Assert.isFalse(campaign.success, 'CMDT rows add to the floor');
        Assert.isTrue(account.success, 'Objects outside the block list stay readable: ' + account.message);
    }

    @IsTest
    static void shouldApplyNameRules_WhenObjectIsDerived() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'VoiceCall'),
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'Call_Note__c'),
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'MyNs__') };
        Test.startTest();
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('AccountFeed'), 'Every standard feed is blocked');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('FeedRevision'), 'Feed* objects are blocked');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('Custom__Feed'), 'Custom object feeds are blocked');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('VoiceCallHistory'), 'History of a blocked object is blocked');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('Call_Note__History'), 'History of a blocked custom object is blocked');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('call_note__c'), 'Names match in any case');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('myns__Moment__c'), 'A prefix row blocks the whole namespace');
        Assert.isTrue(ClaudeMcpQueryTool.isBlockedForClaude('myns__Moment__History'), 'History of a namespaced blocked object is blocked');
        Assert.isFalse(ClaudeMcpQueryTool.isBlockedForClaude('OpportunityFieldHistory'), 'Opportunity history stays readable');
        Assert.isFalse(ClaudeMcpQueryTool.isBlockedForClaude('Feedback__c'), 'A custom object starting with Feed is not a feed');
        Assert.isFalse(ClaudeMcpQueryTool.isBlockedForClaude('Review__c'), 'Unlisted custom objects stay readable');
        Test.stopTest();
    }

    /** Standard objects in the default rows that some orgs don't have. Keep in sync with "may_be_absent" in docs/presets.json. */
    private static final Set<String> MAY_BE_ABSENT = new Set<String>{ 'attachedcontentnote', 'contentnote' };

    @IsTest
    static void shouldResolveEveryBlockListRow_WhenDeployed() {
        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        List<Claude_MCP_Blocked_Object__mdt> rows = Claude_MCP_Blocked_Object__mdt.getAll().values();
        Test.startTest();
        for (Claude_MCP_Blocked_Object__mdt row : rows) {
            String name = row.Object_API_Name__c.toLowerCase('en_US');
            Boolean found = globalDescribe.containsKey(name) || MAY_BE_ABSENT.contains(name);
            if (name.endsWith('__')) {
                for (String objectName : globalDescribe.keySet()) {
                    found = found || objectName.startsWith(name);
                }
            }
            Assert.isTrue(found, 'Block-list row does not match any object in this org (typo, or a feature this org does not have?): ' + row.DeveloperName);
        }
        Test.stopTest();
        Assert.isFalse(rows.isEmpty(), 'Block-list records must be deployed with the class');
    }
}
