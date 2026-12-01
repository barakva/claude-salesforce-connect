/**
 * Tests for ClaudeMcpRecordTool (optional edit tool): blocked objects and lookups are refused, input is validated,
 * values are converted to field types, results keep request order, and an empty block list refuses everything.
 * Most checks call buildRecord (no DML). The save tests accept a Salesforce error (for example an org validation
 * rule on Account) but never a refusal by the tool, so they pass in orgs with their own automation.
 */
@IsTest
private class ClaudeMcpRecordToolTest {

    private static ClaudeMcpRecordTool.Request request(String objectApiName, String recordId, String fieldsJson) {
        ClaudeMcpRecordTool.Request request = new ClaudeMcpRecordTool.Request();
        request.objectApiName = objectApiName;
        request.recordId = recordId;
        request.fieldsJson = fieldsJson;
        return request;
    }

    private static ClaudeMcpRecordTool.Result save(String objectApiName, String recordId, String fieldsJson) {
        return ClaudeMcpRecordTool.saveRecords(new List<ClaudeMcpRecordTool.Request>{
            request(objectApiName, recordId, fieldsJson) })[0];
    }

    private static void assertRefused(String objectApiName, String recordId, String fieldsJson, String expectedText) {
        ClaudeMcpRecordTool.Result result = save(objectApiName, recordId, fieldsJson);
        Assert.isFalse(result.success, 'Must be refused: ' + objectApiName + ' ' + fieldsJson);
        Assert.isNull(result.recordId, 'No record may be saved: ' + objectApiName);
        Assert.isTrue(result.message.startsWith('Refused:'), 'Refusal expected, got: ' + result.message);
        if (expectedText != null) {
            Assert.isTrue(result.message.contains(expectedText), 'Unexpected message for ' + objectApiName + ': ' + result.message);
        }
    }

    /** [object, field]: a standard checkbox the running user may set on create (field-level security differs per org). */
    private static List<String> createableBoolean() {
        for (Schema.SObjectType objectType : new List<Schema.SObjectType>{ Case.SObjectType, Lead.SObjectType,
                Opportunity.SObjectType, Contact.SObjectType, Campaign.SObjectType }) {
            for (Schema.SObjectField field : objectType.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult describe = field.getDescribe();
                if (describe.getType() == Schema.DisplayType.BOOLEAN && describe.isCreateable() && !describe.isCustom()) {
                    return new List<String>{ String.valueOf(objectType), describe.getName() };
                }
            }
        }
        Assert.fail('Test needs one createable standard checkbox on Case, Lead, Opportunity, Contact or Campaign');
        return null;
    }

    /** The tool's checks passed. Salesforce may still reject the save because of the org's own rules. */
    private static void assertGuardPassed(ClaudeMcpRecordTool.Result result) {
        Assert.isTrue(result.success || result.message.startsWith('Salesforce did not save'),
            'The tool must not refuse an allowed save: ' + result.message);
    }

    @IsTest
    static void shouldCreateThenUpdate_WhenObjectIsAllowed() {
        Test.startTest();
        ClaudeMcpRecordTool.Result created = save('Account', null, '{"Name":"Claude MCP edit test","NumberOfEmployees":5}');
        assertGuardPassed(created);
        ClaudeMcpRecordTool.Result updated;
        if (created.success) {
            Assert.areEqual('created', created.action, 'Action for a create');
            updated = save('account', created.recordId, '{"Description":"Updated by Claude"}');
            assertGuardPassed(updated);
        }
        Test.stopTest();
        if (!created.success) {
            // The org's own rules rejected the save: the tool must report Salesforce's status code, not hide it.
            Assert.isTrue(created.message.contains(':'), 'Salesforce error must include a status code: ' + created.message);
            return;
        }
        if (updated.success) {
            Assert.areEqual('updated', updated.action, 'Action for an update');
            Account account = [SELECT Name, NumberOfEmployees, Description FROM Account WHERE Id = :created.recordId];
            Assert.areEqual(5, account.NumberOfEmployees, 'Integer value saved');
            Assert.areEqual('Updated by Claude', account.Description, 'Update saved');
        }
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
            ProfileId = profiles[0].Id, LastName = 'Claude MCP Edit Test', Alias = 'cmcpedit',
            Username = 'cmcpedit.' + unique + '@example.com', Email = 'cmcpedit.' + unique + '@example.com',
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        insert user;
        return user;
    }

    @IsTest
    static void shouldSaveAsSignedInUser_WhenRunAsNonAdmin() {
        User user = nonAdmin();
        ClaudeMcpRecordTool.Result created;
        ClaudeMcpRecordTool.Result blocked;
        Test.startTest();
        System.runAs(user) {
            created = save('Account', null, '{"Name":"Claude MCP non-admin test"}');
            blocked = save('Task', null, '{"Subject":"x"}');
        }
        Test.stopTest();
        assertGuardPassed(created);
        if (created.success) {
            Account account = [SELECT OwnerId FROM Account WHERE Id = :created.recordId];
            Assert.areEqual(user.Id, account.OwnerId, 'The record is saved as the signed-in user, not as an admin');
        }
        Assert.isFalse(blocked.success, 'Blocked objects stay blocked for a non-admin');
        Assert.isTrue(blocked.message.startsWith('Refused:'), blocked.message);
    }

    @IsTest
    static void shouldRefuse_WhenObjectIsBlockedOrSensitive() {
        Test.startTest();
        for (String objectName : new List<String>{ 'Task', 'Event', 'EmailMessage', 'FeedItem', 'AccountFeed',
                'ContentVersion', 'Note', 'Attachment', 'EventRelation' }) {
            assertRefused(objectName, null, '{"Subject":"x"}', 'cannot create or update');
        }
        for (String objectName : new List<String>{ 'User', 'PermissionSetAssignment', 'Group', 'AccountShare',
                'Claude_MCP_Blocked_Object__mdt', 'ObjectPermissions', 'FieldPermissions', 'SetupEntityAccess',
                'UserLogin', 'EmailTemplate', 'Document', 'ContentDocumentLink', 'Product2' }) {
            assertRefused(objectName, null, '{"Name":"x"}', 'cannot create or update');
        }
        // Not in every org (team selling, account teams): refused either as unknown or as not writable
        assertRefused('OpportunityTeamMember', null, '{"Name":"x"}', null);
        assertRefused('AccountTeamMember', null, '{"Name":"x"}', null);
        assertRefused('Some_Event__e', null, '{"Name":"x"}', null);
        Test.stopTest();
    }

    @IsTest
    static void shouldRefuse_WhenLookupCanReachBlockedRecord() {
        Test.startTest();
        assertRefused('Opportunity', null, '{"Name":"x","AccountId":"00U000000000000"}', 'points to a blocked record');
        assertRefused('Case', null, '{"Subject":"x","AccountId":"00T000000000000"}', 'points to a blocked record');
        Test.stopTest();
    }

    @IsTest
    static void shouldRefuse_WhenInputIsInvalid() {
        String fiftyOne = '{';
        for (Integer i = 0; i < ClaudeMcpRecordTool.MAX_FIELDS + 1; i++) {
            fiftyOne += (i > 0 ? ',' : '') + '"F' + i + '__c":1';
        }
        fiftyOne += '}';
        Test.startTest();
        assertRefused(null, null, '{"Name":"x"}', 'objectApiName is required');
        assertRefused('NoSuchObject__c', null, '{"Name":"x"}', 'unknown object');
        assertRefused('Account', null, null, 'fieldsJson is required');
        assertRefused('Account', null, '{"Name":', 'not valid JSON');
        assertRefused('Account', null, '["Name"]', 'must be a JSON object');
        assertRefused('Account', null, '{}', 'has no fields');
        assertRefused('Account', null, fiftyOne, 'more than 50 fields');
        assertRefused('Account', null, '{"Name":"x","name":"y"}', 'appears twice');
        assertRefused('Account', null, '{"NoSuchField__c":"x"}', 'unknown field');
        assertRefused('Account', null, '{"Id":"001000000000000AAA"}', 'cannot be');
        assertRefused('Account', null, '{"Name":{"a":1}}', 'single value');
        assertRefused('Account', null, '{"Name":"x","NumberOfEmployees":"many"}', 'not a valid value');
        assertRefused('Account', '003000000000000AAA', '{"Name":"x"}', 'is not a Account');
        assertRefused('Account', 'not-an-id', '{"Name":"x"}', 'not a valid record Id');
        List<String> flag = createableBoolean();
        assertRefused(flag[0], null, '{"' + flag[1] + '":"maybe"}', 'true or false');
        assertRefused('Contact', null, '{"LastName":"x","Birthdate":"31/12/2026"}', 'not a valid value');
        Test.stopTest();
    }

    @IsTest
    static void shouldConvertValues_WhenTypesMatch() {
        Test.startTest();
        List<String> flag = createableBoolean();
        SObject contact = ClaudeMcpRecordTool.buildRecord(request('Contact', null,
            '{"LastName":"Claude","Birthdate":"1990-05-17","Description":null}'));
        SObject flagged = ClaudeMcpRecordTool.buildRecord(request(flag[0], null, '{"' + flag[1] + '":true}'));
        SObject flaggedText = ClaudeMcpRecordTool.buildRecord(request(flag[0], null, '{"' + flag[1] + '":"false"}'));
        SObject account = ClaudeMcpRecordTool.buildRecord(request('Account', null,
            '{"Name":"x","NumberOfEmployees":12,"AnnualRevenue":1250.5,"OwnerId":"' + UserInfo.getUserId() + '"}'));
        Test.stopTest();
        Assert.areEqual(Date.newInstance(1990, 5, 17), contact.get('Birthdate'), 'Date');
        Assert.areEqual(true, flagged.get(flag[1]), 'Boolean');
        Assert.areEqual(false, flaggedText.get(flag[1]), 'Boolean from text');
        Assert.isNull(contact.get('Description'), 'null clears a field');
        Assert.areEqual(12, account.get('NumberOfEmployees'), 'Integer');
        Assert.areEqual(1250.5, account.get('AnnualRevenue'), 'Currency');
        Assert.areEqual(UserInfo.getUserId(), account.get('OwnerId'), 'Lookup to an allowed object');
    }

    @IsTest
    static void shouldRefuseNamespaceFields_WhenPrefixIsBlocked() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>{
            new Claude_MCP_Blocked_Object__mdt(Object_API_Name__c = 'MyNs__') };
        Test.startTest();
        assertRefused('Account', null, '{"Name":"x","myns__Call_Notes__c":"y"}', 'blocked package');
        Test.stopTest();
    }

    @IsTest
    static void shouldAcceptWholeNumbersInAnyForm() {
        Test.startTest();
        SObject five = ClaudeMcpRecordTool.buildRecord(request('Account', null, '{"Name":"x","NumberOfEmployees":5.0}'));
        SObject thousand = ClaudeMcpRecordTool.buildRecord(request('Account', null, '{"Name":"x","NumberOfEmployees":1e3}'));
        Test.stopTest();
        Assert.areEqual(5, five.get('NumberOfEmployees'), '5.0 is a whole number');
        Assert.areEqual(1000, thousand.get('NumberOfEmployees'), '1e3 is a whole number');
        assertRefused('Account', null, '{"Name":"x","NumberOfEmployees":5.5}', 'whole number');
    }

    @IsTest
    static void shouldRedactBlockedIds_WhenErrorTextHasThem() {
        Test.startTest();
        String text = ClaudeMcpRecordTool.redactBlockedIds('Blocked by task 00T000000000000 on account 001000000000000AAA');
        Test.stopTest();
        Assert.isFalse(text.contains('00T000000000000'), 'Task Id redacted: ' + text);
        Assert.isTrue(text.contains('001000000000000AAA'), 'Account Id kept: ' + text);
        Assert.isTrue(text.contains('[blocked record]'), text);
    }

    @IsTest
    static void shouldKeepRequestOrder_WhenRequestsAreMixed() {
        Test.startTest();
        List<ClaudeMcpRecordTool.Result> results = ClaudeMcpRecordTool.saveRecords(new List<ClaudeMcpRecordTool.Request>{
            request('Task', null, '{"Subject":"x"}'),
            request('Account', null, '{"Name":"Claude MCP order test"}'),
            null });
        Test.stopTest();
        Assert.areEqual(3, results.size(), 'One result per request');
        Assert.isFalse(results[0].success, 'Blocked request refused');
        assertGuardPassed(results[1]);
        Assert.isFalse(results[2].success, 'Null request refused');
        Assert.isTrue(ClaudeMcpRecordTool.saveRecords(null).isEmpty(), 'Null list returns no results');
    }

    @IsTest
    static void shouldRefuseEverything_WhenBlockListIsEmpty() {
        ClaudeMcpQueryTool.blockRowsOverride = new List<Claude_MCP_Blocked_Object__mdt>();
        Test.startTest();
        ClaudeMcpRecordTool.Result result = save('Account', null, '{"Name":"x"}');
        Test.stopTest();
        Assert.isFalse(result.success, 'Empty block list must refuse every save');
        Assert.areEqual(ClaudeMcpQueryTool.NO_BLOCK_LIST, result.message, 'Block-list message');
    }

    @IsTest
    static void shouldReturnSalesforceError_WhenSaveFails() {
        Test.startTest();
        ClaudeMcpRecordTool.Result result = save('Contact', null, '{"FirstName":"No last name"}');
        Test.stopTest();
        Assert.isFalse(result.success, 'A missing required field fails the save');
        Assert.isTrue(result.message.startsWith('Salesforce did not save'), 'Salesforce error returned: ' + result.message);
        Assert.isNull(result.action, 'No action on failure');
    }
}
