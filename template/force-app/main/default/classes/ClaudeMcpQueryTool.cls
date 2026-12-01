/**
 * MCP tool "Query Salesforce records" for a custom Salesforce Hosted MCP server
 * (ClaudeMcpReadOnly or ClaudeMcpReadWrite in claude-salesforce-connect).
 * Runs one read-only SOQL SELECT as the calling user (AccessLevel.USER_MODE: CRUD, FLS, sharing) after a
 * fail-closed guard that refuses every SOQL path to a blocked object.
 * Block list = CODE FLOOR (below, not removable) + name rules (feeds, history) + Claude_MCP_Blocked_Object__mdt records.
 * The guard executes the query rebuilt from its own tokens, so the platform runs exactly what was checked.
 * This is a guardrail for the Claude connector path, not a security boundary: see guides/security.md.
 * This class is global only because hosted MCP discovers global invocable methods.
 */
global with sharing class ClaudeMcpQueryTool {

    @TestVisible private static final Integer MAX_ROWS = 200;
    @TestVisible private static final Integer TOP_LIMIT = 201;
    @TestVisible private static final Integer CHILD_LIMIT = 50;
    @TestVisible private static final Integer MAX_DEPTH = 6;
    @TestVisible private static final Integer MAX_CHARS = 10000;
    @TestVisible private static final Integer MAX_HEAP = 1500000; // rows + their JSON must stay well under the 6 MB heap limit
    private static final String LOCALE = 'en_US';
    @TestVisible private static final String REFUSED = 'Refused: this query reaches data your Salesforce admin blocked for Claude (for example emails, meetings, tasks, Chatter or files).';
    private static final String TOO_LARGE = 'Refused: the result is too large. Select fewer fields, add filters, or use COUNT/SUM/GROUP BY.';
    @TestVisible private static final String NO_BLOCK_LIST = 'Refused: the block list is not loaded. Ask the Salesforce admin to check Claude_MCP_Blocked_Object__mdt.';

    private static final Set<String> CODE_FLOOR = new Set<String>{
        'task', 'event', 'emailmessage', 'activityhistory', 'openactivity', 'recentlyviewed',
        'activityfieldhistory', 'taskrelation', 'taskwhorelation', 'eventwhorelation', 'lookedupfromactivity', 'emailstatus',
        'fieldhistoryarchive' };
    private static final Set<String> AGGREGATES = new Set<String>{ 'count', 'count_distinct', 'sum', 'min', 'max', 'avg' };
    /** Audit lookups every object has; they never make an object a "detail" of blocked data. */
    private static final Set<String> AUDIT_FIELDS = new Set<String>{ 'createdbyid', 'lastmodifiedbyid' };
    private static final Pattern ALIAS_PATTERN = Pattern.compile('[A-Za-z][A-Za-z0-9_]*');
    private static final Pattern VALUE_PATTERN = Pattern.compile(
        '-?[0-9]+(\\.[0-9]+)?|[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2}))?');
    private static final Pattern FORMULA_PATH_PATTERN = Pattern.compile('[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+');
    private static final Pattern IDENTIFIER_PATTERN = Pattern.compile('[A-Za-z][A-Za-z0-9_]*');
    // Namespace prefixes (ending in "__") that are always blocked. Empty by default; prefer CMDT rows.
    // Example: new Set<String>{ 'myns__' } blocks every object of the managed package "myns".
    private static final Set<String> CODE_FLOOR_PREFIXES = new Set<String>();
    private static final Set<String> REJECTED_WORDS = new Set<String>{
        'typeof', 'for', 'with', 'all', 'rows', 'update', 'tracking', 'viewstat' };
    private static final Set<String> STRUCTURE_WORDS = new Set<String>{ 'select', 'from', 'using', 'scope', 'by', 'as' };
    private static final Map<String, Integer> CLAUSE_STAGE = new Map<String, Integer>{
        'using' => 2, 'where' => 3, 'group' => 4, 'having' => 5, 'order' => 6, 'limit' => 7, 'offset' => 8 };
    private static final Set<String> OPERATOR_WORDS = new Set<String>{
        'and', 'or', 'not', 'in', 'like', 'includes', 'excludes', 'null', 'true', 'false',
        'asc', 'desc', 'nulls', 'first', 'last', 'rollup', 'cube' };
    private static final Set<String> FUNCTIONS = new Set<String>{
        'count', 'count_distinct', 'sum', 'min', 'max', 'avg', 'tolabel', 'format', 'convertcurrency',
        'converttimezone', 'calendar_month', 'calendar_quarter', 'calendar_year', 'day_in_month', 'day_in_week',
        'day_in_year', 'day_only', 'fiscal_month', 'fiscal_quarter', 'fiscal_year', 'hour_in_day',
        'week_in_month', 'week_in_year', 'grouping' };
    private static final Set<String> DATE_LITERALS = new Set<String>{
        'yesterday', 'today', 'tomorrow', 'last_week', 'this_week', 'next_week', 'last_month', 'this_month',
        'next_month', 'last_90_days', 'next_90_days', 'this_quarter', 'last_quarter', 'next_quarter', 'this_year',
        'last_year', 'next_year', 'this_fiscal_quarter', 'last_fiscal_quarter', 'next_fiscal_quarter',
        'this_fiscal_year', 'last_fiscal_year', 'next_fiscal_year' };
    private static final String N_DATE_LITERAL = '((last|next)_n_[a-z_]+|n_[a-z_]+_ago):[0-9]+';

    private enum ScopeKind { TOP, CHILD, SEMI }

    /** Test hook: replaces the custom metadata rows (an empty list simulates a missing block list). */
    @TestVisible private static List<Claude_MCP_Blocked_Object__mdt> blockRowsOverride;

    private static Set<String> blockedNames;
    private static Set<String> blockedPrefixes;
    private static Map<String, Schema.SObjectType> globalDescribe;
    private static final Map<String, Boolean> BLOCKED_BY_KEY_PREFIX = new Map<String, Boolean>();
    private static final Map<Schema.SObjectType, Boolean> BLOCKED_BY_TYPE = new Map<Schema.SObjectType, Boolean>();
    private static final Set<Schema.SObjectType> IN_PROGRESS = new Set<Schema.SObjectType>();
    private static Integer cycleHits = 0;
    private static final Map<String, Map<String, Schema.DescribeFieldResult>> RELATIONSHIPS_BY_OBJECT =
        new Map<String, Map<String, Schema.DescribeFieldResult>>();

    /** Tool input. */
    global class Request {
        @InvocableVariable(required=true label='SOQL' description='A single read-only SOQL SELECT. Use COUNT(Id), not COUNT(). Results return at most 200 rows; for more, page with WHERE Id > \'<last Id>\' ORDER BY Id, or use COUNT/SUM/GROUP BY. Schema: query FieldDefinition or EntityDefinition (e.g. SELECT QualifiedApiName, DataType FROM FieldDefinition WHERE EntityDefinition.QualifiedApiName = \'Opportunity\'). Aggregates read every matching row: COUNT/SUM over more than 50,000 rows fails, so add filters. No TYPEOF, FOR, WITH, FIELDS() or bind variables. Emails, meetings, tasks, Chatter, files and other objects the admin blocked are not available.')
        global String soql;
    }

    /** Tool output. */
    global class Result {
        @InvocableVariable(label='Success' description='True when the query ran and passed every check.')
        global Boolean success;
        @InvocableVariable(label='Message' description='Refusal reason, Salesforce error, or paging hint.')
        global String message;
        @InvocableVariable(label='Records JSON' description='JSON array of the returned records (at most 200).')
        global String json;
        @InvocableVariable(label='Returned' description='Number of records in Records JSON.')
        global Integer returned;
        @InvocableVariable(label='More Rows' description='True when more than 200 rows matched.')
        global Boolean moreRows;
    }

    /** A refusal. Public so the optional edit tool (ClaudeMcpRecordTool) can tell refusals from other errors. */
    public class GuardException extends Exception {}

    /**
     * Runs each SOQL request through the guard, then as the calling user.
     * @param requests one request per SOQL statement (hosted MCP sends one)
     * @return one Result per request; refusals and Salesforce errors are returned, never thrown
     */
    @InvocableMethod(label='Query Salesforce records' description='Run one read-only SOQL query on Salesforce CRM data (Opportunities, Accounts, Contacts, Leads, products, campaigns, history, schema) as the signed-in user. Emails, meetings, tasks, Chatter, files and other objects the admin blocked are not available.' category='Claude MCP')
    global static List<Result> queryRecords(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request request : requests ?? new List<Request>()) {
            results.add(runQuery(request?.soql));
        }
        return results;
    }

    private static Result runQuery(String soql) {
        Result result = new Result();
        result.success = false;
        result.returned = 0;
        result.moreRows = false;
        try {
            loadBlockList();
            String safeSoql = new SoqlGuard(soql).validate();
            List<SObject> rows;
            try {
                rows = Database.queryWithBinds(safeSoql, new Map<String, Object>(), AccessLevel.USER_MODE);
            } catch (QueryException e) {
                result.message = e.getMessage();
                return result;
            } catch (Exception e) {
                result.message = e.getTypeName() + ': ' + e.getMessage();
                return result;
            }
            for (SObject row : rows) {
                if (Limits.getHeapSize() > MAX_HEAP) {
                    throw new GuardException(TOO_LARGE);
                }
                checkRecord(row);
            }
            writeRows(result, rows);
        } catch (GuardException e) {
            result.message = e.getMessage();
        }
        return result;
    }

    /** Test hook: returns the query exactly as the guard would execute it (or throws GuardException). */
    @TestVisible
    private static String guardedSoql(String soql) {
        loadBlockList();
        return new SoqlGuard(soql).validate();
    }

    /** Test hook: runs the output check on in-memory records. */
    @TestVisible
    private static void checkRecords(List<SObject> rows) {
        loadBlockList();
        for (SObject row : rows) {
            checkRecord(row);
        }
    }

    @TestVisible
    private static void writeRows(Result result, List<SObject> rows) {
        if (Limits.getHeapSize() > MAX_HEAP) {
            throw new GuardException(TOO_LARGE);
        }
        List<SObject> page = new List<SObject>();
        for (Integer i = 0; i < Math.min(rows.size(), MAX_ROWS); i++) {
            page.add(rows[i]);
        }
        result.json = JSON.serialize(page);
        if (Limits.getHeapSize() > 2 * MAX_HEAP) {
            result.json = null;
            throw new GuardException(TOO_LARGE);
        }
        result.returned = page.size();
        result.moreRows = rows.size() > MAX_ROWS;
        result.success = true;
        result.message = 'OK';
        if (result.moreRows) {
            String lastId = String.valueOf(page[page.size() - 1].getPopulatedFieldsAsMap().get('Id'));
            Boolean pageable = lastId != null && !lastId.startsWith('000'); // FieldDefinition rows: 000000000000000AAA
            result.message = 'More rows exist. ' + (pageable ? 'Continue with WHERE Id > \'' + lastId + '\' ORDER BY Id, or ' : 'Add filters, or ')
                + 'use COUNT/SUM/GROUP BY.';
        }
    }

    // ─── Block list ──────────────────────────────────────────────────────

    private static void loadBlockList() {
        if (blockedNames != null) {
            return;
        }
        List<Claude_MCP_Blocked_Object__mdt> rows = blockRowsOverride ?? Claude_MCP_Blocked_Object__mdt.getAll().values();
        if (rows.isEmpty()) {
            throw new GuardException(NO_BLOCK_LIST);
        }
        Set<String> names = new Set<String>(CODE_FLOOR);
        Set<String> prefixes = new Set<String>(CODE_FLOOR_PREFIXES);
        for (Claude_MCP_Blocked_Object__mdt row : rows) {
            String value = row.Object_API_Name__c?.trim()?.toLowerCase(LOCALE);
            if (String.isBlank(value)) {
                continue;
            }
            if (value.endsWith('__')) {
                prefixes.add(value);
            } else {
                names.add(value);
            }
        }
        blockedNames = names;
        blockedPrefixes = prefixes;
    }

    /**
     * Name rules: true when Claude must not read this sObject. Floor, CMDT rows, namespace prefixes,
     * every Chatter object (feeds, messages, conversations), and the history, field history, share and tag objects of a blocked object.
     */
    @TestVisible
    private static Boolean isBlocked(String objectApiName) {
        String low = objectApiName.toLowerCase(LOCALE);
        if (blockedNames.contains(low) || hasBlockedPrefix(low)) {
            return true;
        }
        Boolean standard = !low.contains('__');
        if ((standard && (low.startsWith('feed') || low.endsWith('feed') || low.startsWith('chatter'))) || low.endsWith('__feed')) {
            return true;
        }
        for (String suffix : new List<String>{ '__history', '__share', '__tag' }) {
            if (low.endsWith(suffix)) {
                return isBlocked(objectApiName.left(objectApiName.length() - suffix.length()) + '__c');
            }
        }
        if (standard) {
            for (String suffix : new List<String>{ 'fieldhistory', 'history', 'share' }) {
                if (low.endsWith(suffix) && low.length() > suffix.length()
                        && isBlocked(objectApiName.left(objectApiName.length() - suffix.length()))) {
                    return true;
                }
            }
        }
        return false;
    }

    private static Boolean hasBlockedPrefix(String lowName) {
        for (String prefix : blockedPrefixes) {
            if (lowName.startsWith(prefix)) {
                return true;
            }
        }
        return false;
    }

    /** True when a field or relationship name belongs to a blocked namespace (e.g. myns__Notes__c on Opportunity). */
    @TestVisible
    private static Boolean isBlockedField(String fieldOrRelationship) {
        return hasBlockedPrefix(fieldOrRelationship.trim().toLowerCase(LOCALE));
    }

    /**
     * Name rules, plus a structural rule: an object is blocked when it has a required lookup whose every
     * target is blocked. Such an object is a detail of blocked data (TaskRelation, ContentDistribution,
     * ContentDocumentLink, a master-detail child of a blocked custom object).
     */
    private static Boolean isBlocked(Schema.SObjectType objectType) {
        Boolean cached = BLOCKED_BY_TYPE.get(objectType);
        if (cached != null) {
            return cached;
        }
        if (IN_PROGRESS.contains(objectType)) {
            cycleHits++; // a lookup cycle: assume "not blocked" for now, and don't cache results that relied on it
            return false;
        }
        Schema.DescribeSObjectResult describe = objectType.getDescribe();
        Boolean blocked = isBlocked(describe.getName());
        if (!blocked) {
            Integer hitsBefore = cycleHits;
            IN_PROGRESS.add(objectType);
            try {
                for (Schema.SObjectField field : describe.fields.getMap().values()) {
                    Schema.DescribeFieldResult fieldDescribe = field.getDescribe();
                    if (fieldDescribe.getType() == Schema.DisplayType.REFERENCE && !fieldDescribe.isNillable()
                            && !fieldDescribe.isDefaultedOnCreate()
                            && !AUDIT_FIELDS.contains(fieldDescribe.getName().toLowerCase(LOCALE))
                            && allBlocked(fieldDescribe.getReferenceTo())) {
                        blocked = true;
                        break;
                    }
                }
            } finally {
                IN_PROGRESS.remove(objectType);
            }
            if (!blocked && cycleHits != hitsBefore && !IN_PROGRESS.isEmpty()) {
                return false; // provisional: depends on an object still being checked higher up
            }
        }
        BLOCKED_BY_TYPE.put(objectType, blocked);
        return blocked;
    }

    private static Boolean allBlocked(List<Schema.SObjectType> targets) {
        if (targets.isEmpty()) {
            return false;
        }
        for (Schema.SObjectType target : targets) {
            if (!isBlocked(target)) {
                return false;
            }
        }
        return true;
    }

    /**
     * Shared block-list check for the optional edit tool (ClaudeMcpRecordTool), so both tools use one list.
     * Applies the name rules and, for objects that exist in this org, the structural rule.
     * @param objectApiName sObject API name, any case
     * @return true when Claude must not read or write this sObject
     * @throws GuardException when the block list is empty (fail closed)
     */
    public static Boolean isBlockedForClaude(String objectApiName) {
        loadBlockList();
        Schema.SObjectType objectType = findObject(objectApiName.trim());
        return objectType != null ? isBlocked(objectType) : isBlocked(objectApiName.trim());
    }

    /**
     * Shared field check for the optional edit tool: true when the field belongs to a blocked namespace.
     * @throws GuardException when the block list is empty (fail closed)
     */
    public static Boolean isBlockedFieldForClaude(String fieldApiName) {
        loadBlockList();
        return isBlockedField(fieldApiName);
    }

    // ─── Output check (defence in depth) ─────────────────────────────────

    private static void checkRecord(SObject record) {
        if (!(record instanceof AggregateResult) && isBlocked(record.getSObjectType())) {
            throw new GuardException(REFUSED);
        }
        for (Object value : record.getPopulatedFieldsAsMap().values()) {
            // List first: a child-subquery List<Opportunity> also passes "instanceof SObject"
            if (value instanceof List<SObject>) {
                for (SObject child : (List<SObject>) value) {
                    checkRecord(child);
                }
            } else if (value instanceof SObject) {
                checkRecord((SObject) value);
            } else if (value instanceof Id) {
                checkIdValue(String.valueOf(value));
            }
        }
    }

    private static void checkIdValue(String value) {
        if (value.length() != 15 && value.length() != 18) {
            return;
        }
        String keyPrefix = value.left(3);
        Boolean blocked = BLOCKED_BY_KEY_PREFIX.get(keyPrefix);
        if (blocked == null) {
            blocked = false;
            try {
                Schema.SObjectType idType = Id.valueOf(value).getSObjectType();
                blocked = idType != null && isBlocked(idType);
            } catch (SObjectException e) {
                blocked = false; // no sObject for this key prefix (e.g. FieldDefinition Id 000000000000000AAA)
            } catch (StringException e) {
                blocked = false; // text that only looks like an Id
            }
            BLOCKED_BY_KEY_PREFIX.put(keyPrefix, blocked);
        }
        if (blocked) {
            throw new GuardException(REFUSED);
        }
    }

    // ─── Describe helpers ────────────────────────────────────────────────

    private static Schema.SObjectType findObject(String name) {
        globalDescribe = globalDescribe ?? Schema.getGlobalDescribe();
        return globalDescribe.get(name.toLowerCase(LOCALE));
    }

    private static Map<String, Schema.DescribeFieldResult> relationshipsOf(Schema.SObjectType objectType) {
        String key = objectType.getDescribe().getName();
        Map<String, Schema.DescribeFieldResult> byName = RELATIONSHIPS_BY_OBJECT.get(key);
        if (byName == null) {
            byName = new Map<String, Schema.DescribeFieldResult>();
            for (Schema.SObjectField field : objectType.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult describe = field.getDescribe();
                // Any type: FieldDefinition.EntityDefinitionId is STRING with a relationship
                if (describe.getRelationshipName() != null && !describe.getReferenceTo().isEmpty()) {
                    byName.put(describe.getRelationshipName().toLowerCase(LOCALE), describe);
                }
            }
            RELATIONSHIPS_BY_OBJECT.put(key, byName);
        }
        return byName;
    }

    // ─── SOQL guard ──────────────────────────────────────────────────────

    private class Token {
        String kind; // W word, L literal, V value (number/date), P punctuation/operator
        String text;
        String low;
        Token(String kind, String text) {
            this.kind = kind;
            this.text = text;
            this.low = text.toLowerCase(LOCALE);
        }
    }

    private with sharing class SoqlGuard {
        private final String soql;
        private final List<Token> tokens = new List<Token>();
        private final Map<Integer, String> replaceAt = new Map<Integer, String>();
        private final Map<Integer, String> insertBefore = new Map<Integer, String>();
        private Integer pos = 0;
        private Integer depth = 0;

        SoqlGuard(String soql) {
            this.soql = soql;
        }

        /** Validates the query and returns it rebuilt from the checked tokens (with LIMIT clamps). */
        String validate() {
            if (String.isBlank(soql)) {
                throw new GuardException('Refused: the query is empty.');
            }
            if (soql.length() > MAX_CHARS) {
                throw new GuardException('Refused: the query is longer than ' + MAX_CHARS + ' characters.');
            }
            tokenize();
            for (Token token : tokens) {
                if (token.kind == 'W' && REJECTED_WORDS.contains(token.low)) {
                    throw new GuardException('Refused: "' + token.text + '" is not allowed (no TYPEOF, FOR, WITH, ALL ROWS or UPDATE clauses).');
                }
            }
            parseScope(ScopeKind.TOP, null);
            if (pos != tokens.size()) {
                throw new GuardException('Refused: unexpected text after the query near "' + tokens[pos].text + '".');
            }
            return rebuild();
        }

        private void tokenize() {
            Integer n = soql.length();
            Integer i = 0;
            while (i < n) {
                Integer c = soql.charAt(i);
                if (c == 32 || c == 9 || c == 10 || c == 13) {
                    i++;
                } else if (c == 39) {
                    i = readLiteral(i);
                } else if (isLetter(c) || c == 95) {
                    Integer j = i;
                    while (j < n && (isLetter(soql.charAt(j)) || isDigit(soql.charAt(j)) || soql.charAt(j) == 95 || soql.charAt(j) == 46)) {
                        j++;
                    }
                    if (j + 1 < n && soql.charAt(j) == 58 && isDigit(soql.charAt(j + 1))) { // LAST_N_DAYS:30
                        j++;
                        while (j < n && isDigit(soql.charAt(j))) {
                            j++;
                        }
                    }
                    tokens.add(new Token('W', soql.substring(i, j)));
                    i = j;
                } else if (isDigit(c) || (c == 45 && i + 1 < n && isDigit(soql.charAt(i + 1)))) {
                    Integer j = i + 1;
                    while (j < n && (isDigit(soql.charAt(j)) || isLetter(soql.charAt(j)) || soql.charAt(j) == 45
                            || soql.charAt(j) == 58 || soql.charAt(j) == 46 || soql.charAt(j) == 43)) {
                        j++;
                    }
                    String value = soql.substring(i, j);
                    if (!VALUE_PATTERN.matcher(value).matches()) {
                        throw new GuardException('Refused: "' + value + '" is not a valid number or date.');
                    }
                    tokens.add(new Token('V', value));
                    i = j;
                } else if ((c == 33 || c == 60 || c == 62) && i + 1 < n && (soql.charAt(i + 1) == 61 || (c == 60 && soql.charAt(i + 1) == 62))) {
                    tokens.add(new Token('P', soql.substring(i, i + 2))); // != <= >= <>
                    i += 2;
                } else if (c == 40 || c == 41 || c == 44 || c == 61 || c == 60 || c == 62) {
                    tokens.add(new Token('P', soql.substring(i, i + 1))); // ( ) , = < >
                    i++;
                } else {
                    throw new GuardException('Refused: the character "' + soql.substring(i, i + 1)
                        + '" is not allowed (no bind variables, comments, semicolons or double quotes).');
                }
            }
        }

        /** Left-to-right literal scan: a backslash consumes exactly the next character; an unescaped quote closes. */
        private Integer readLiteral(Integer start) {
            Integer j = start + 1;
            while (j < soql.length()) {
                Integer c = soql.charAt(j);
                if (c == 92) {
                    j += 2;
                } else if (c == 39) {
                    tokens.add(new Token('L', soql.substring(start, j + 1)));
                    return j + 1;
                } else {
                    j++;
                }
            }
            throw new GuardException('Refused: a string literal is not closed.');
        }

        private Boolean isLetter(Integer c) {
            return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
        }

        private Boolean isDigit(Integer c) {
            return c >= 48 && c <= 57;
        }

        private Boolean isPunct(Integer index, String text) {
            return index < tokens.size() && tokens[index].kind == 'P' && tokens[index].text == text;
        }

        private Boolean isWord(Integer index, String low) {
            return index < tokens.size() && tokens[index].kind == 'W' && tokens[index].low == low;
        }

        private String nextWord(String what) {
            if (pos >= tokens.size() || tokens[pos].kind != 'W') {
                throw new GuardException('Refused: expected ' + what + '.');
            }
            return tokens[pos++].text;
        }

        private void expectWord(String low) {
            if (!isWord(pos, low)) {
                throw new GuardException('Refused: expected "' + low.toUpperCase() + '".');
            }
            pos++;
        }

        /** SELECT <items> FROM <object> [alias] [USING SCOPE x] [WHERE] [GROUP BY] [HAVING] [ORDER BY] [LIMIT] [OFFSET]. */
        private void parseScope(ScopeKind kind, Schema.SObjectType parentType) {
            if (++depth > MAX_DEPTH) {
                throw new GuardException('Refused: too many nested subqueries.');
            }
            expectWord('select');
            Integer selectStart = pos;
            Integer fromIndex = findFrom(pos);
            Boolean aggregate = hasAggregate(selectStart, fromIndex);
            pos = fromIndex + 1;
            Schema.SObjectType scopeType = resolveScopeObject(kind, parentType, nextWord('an object name after FROM'));
            String alias = null;
            if (pos < tokens.size() && tokens[pos].kind == 'W' && !CLAUSE_STAGE.containsKey(tokens[pos].low)) {
                if (tokens[pos].low == 'as') {
                    pos++;
                }
                alias = nextWord('an alias');
                if (STRUCTURE_WORDS.contains(alias.toLowerCase(LOCALE)) || OPERATOR_WORDS.contains(alias.toLowerCase(LOCALE))
                        || !ALIAS_PATTERN.matcher(alias).matches()) {
                    throw new GuardException('Refused: "' + alias + '" cannot be an alias.');
                }
            }
            Integer afterFrom = pos;
            pos = selectStart;
            parseBody(scopeType, alias, true, fromIndex);
            pos = afterFrom;
            parseClauses(kind, scopeType, alias, aggregate);
            depth--;
        }

        /** True when the SELECT list (outside subqueries) calls COUNT, SUM, MIN, MAX, AVG or COUNT_DISTINCT. */
        private Boolean hasAggregate(Integer startIndex, Integer endIndex) {
            Integer level = 0;
            for (Integer i = startIndex; i < endIndex; i++) {
                if (isPunct(i, '(')) {
                    level++;
                } else if (isPunct(i, ')')) {
                    level--;
                } else if (level == 0 && tokens[i].kind == 'W' && AGGREGATES.contains(tokens[i].low) && isPunct(i + 1, '(')) {
                    return true;
                }
            }
            return false;
        }

        private void parseClauses(ScopeKind kind, Schema.SObjectType scopeType, String alias, Boolean aggregate) {
            Integer stage = 1;
            Boolean limitSeen = false;
            Boolean grouped = false;
            Integer cap = kind == ScopeKind.TOP ? TOP_LIMIT : CHILD_LIMIT;
            while (pos < tokens.size() && !isPunct(pos, ')')) {
                Integer next = tokens[pos].kind == 'W' ? CLAUSE_STAGE.get(tokens[pos].low) : null;
                if (next == null || next <= stage) {
                    throw new GuardException('Refused: unexpected "' + tokens[pos].text + '" (clause order is WHERE, GROUP BY, HAVING, ORDER BY, LIMIT, OFFSET).');
                }
                stage = next;
                String clause = tokens[pos++].low;
                Boolean singleRow = aggregate && !grouped; // e.g. SELECT COUNT(Id) FROM Account: one row, LIMIT not allowed
                if (singleRow && (clause == 'limit' || clause == 'offset')) {
                    throw new GuardException('Refused: LIMIT and OFFSET cannot be used with COUNT, SUM, MIN, MAX or AVG without GROUP BY.');
                }
                if (clause == 'using') {
                    expectWord('scope');
                    nextWord('a scope name');
                } else if (clause == 'group' || clause == 'order') {
                    expectWord('by');
                    grouped = grouped || clause == 'group';
                    parseBody(scopeType, alias, false, tokens.size());
                } else if (clause == 'where' || clause == 'having') {
                    parseBody(scopeType, alias, false, tokens.size());
                } else if (clause == 'limit') {
                    limitSeen = true;
                    Integer value = readNumber();
                    if (kind != ScopeKind.SEMI && value > cap) {
                        replaceAt.put(pos - 1, String.valueOf(cap));
                    }
                } else {
                    if (!limitSeen && kind != ScopeKind.SEMI) {
                        insertBefore.put(pos - 1, 'LIMIT ' + cap); // LIMIT must precede OFFSET
                        limitSeen = true;
                    }
                    readNumber();
                }
            }
            if (!limitSeen && kind != ScopeKind.SEMI && !(aggregate && !grouped)) {
                insertBefore.put(pos, 'LIMIT ' + cap);
            }
        }

        private Integer readNumber() {
            if (pos >= tokens.size() || tokens[pos].kind != 'V' || !tokens[pos].text.isNumeric()) {
                throw new GuardException('Refused: LIMIT and OFFSET need a whole number.');
            }
            String digits = tokens[pos++].text;
            return digits.length() > 6 ? 1000000 : Integer.valueOf(digits);
        }

        private Integer findFrom(Integer start) {
            Integer depth = 0;
            for (Integer i = start; i < tokens.size(); i++) {
                if (isPunct(i, '(')) {
                    depth++;
                } else if (isPunct(i, ')')) {
                    if (--depth < 0) {
                        break;
                    }
                } else if (depth == 0 && isWord(i, 'from')) {
                    return i;
                }
            }
            throw new GuardException('Refused: no FROM clause found.');
        }

        /** Checks every token of a SELECT list (inSelect) or of a WHERE/GROUP BY/HAVING/ORDER BY clause. */
        private void parseBody(Schema.SObjectType scopeType, String alias, Boolean inSelect, Integer endIndex) {
            Integer depth = 0;
            while (pos < endIndex) {
                Token token = tokens[pos];
                if (token.kind == 'P' && token.text == '(') {
                    if (isWord(pos + 1, 'select')) {
                        pos++;
                        parseScope(inSelect ? ScopeKind.CHILD : ScopeKind.SEMI, scopeType);
                        if (!isPunct(pos, ')')) {
                            throw new GuardException('Refused: subquery is not closed.');
                        }
                    } else {
                        depth++;
                    }
                } else if (token.kind == 'P' && token.text == ')') {
                    if (depth == 0) {
                        return;
                    }
                    depth--;
                } else if (token.kind == 'W') {
                    if (!inSelect && depth == 0 && CLAUSE_STAGE.containsKey(token.low)) {
                        return;
                    }
                    checkWord(scopeType, alias, inSelect);
                }
                pos++;
            }
        }

        private void checkWord(Schema.SObjectType scopeType, String alias, Boolean inSelect) {
            Token token = tokens[pos];
            Boolean callsFunction = isPunct(pos + 1, '(');
            if (STRUCTURE_WORDS.contains(token.low) || CLAUSE_STAGE.containsKey(token.low)) {
                throw new GuardException('Refused: unexpected "' + token.text + '".');
            }
            if (OPERATOR_WORDS.contains(token.low) || DATE_LITERALS.contains(token.low)
                    || Pattern.matches(N_DATE_LITERAL, token.low)) {
                return;
            }
            if (callsFunction) {
                if (token.low == 'count' && isPunct(pos + 2, ')')) {
                    throw new GuardException('Refused: COUNT() is not supported here. Use COUNT(Id) instead.');
                }
                if (!FUNCTIONS.contains(token.low)) {
                    throw new GuardException('Refused: the function ' + token.text + '() is not allowed.');
                }
                return;
            }
            if (inSelect && pos > 0 && isPunct(pos - 1, ')')) {
                if (!ALIAS_PATTERN.matcher(token.text).matches()) {
                    throw new GuardException('Refused: "' + token.text + '" cannot be an alias.');
                }
                return; // alias of an aggregate or function, e.g. COUNT(Id) total
            }
            resolvePath(scopeType, alias, token.text);
        }

        private Schema.SObjectType resolveScopeObject(ScopeKind kind, Schema.SObjectType parentType, String name) {
            Schema.SObjectType scopeType;
            if (kind == ScopeKind.CHILD) {
                for (Schema.ChildRelationship relationship : parentType.getDescribe().getChildRelationships()) {
                    if (relationship.getRelationshipName() != null && relationship.getRelationshipName().equalsIgnoreCase(name)) {
                        scopeType = relationship.getChildSObject();
                        break;
                    }
                }
                if (scopeType == null) {
                    throw new GuardException('Refused: "' + name + '" is not a child relationship of ' + parentType + '.');
                }
            } else {
                scopeType = findObject(name);
                if (scopeType == null || !scopeType.getDescribe().isQueryable()) {
                    throw new GuardException('Refused: unknown or non-queryable object "' + name + '".');
                }
            }
            if (isBlocked(scopeType)) {
                throw new GuardException(REFUSED);
            }
            return scopeType;
        }

        /** Resolves a field path hop by hop; any hop that can reach a blocked object is refused. */
        private void resolvePath(Schema.SObjectType scopeType, String alias, String path) {
            List<String> parts = path.split('\\.');
            if (alias != null && parts.size() > 1 && parts[0].equalsIgnoreCase(alias)) {
                parts.remove(0); // alias wins over a same-named relationship, like SOQL
            }
            for (String part : parts) {
                if (isBlockedField(part)) {
                    throw new GuardException(REFUSED); // a field of a blocked namespace on an allowed object
                }
            }
            Schema.SObjectType current = scopeType;
            for (Integer i = 0; i < parts.size() - 1; i++) {
                Schema.DescribeFieldResult hop = relationshipsOf(current).get(parts[i].toLowerCase(LOCALE));
                if (hop == null) {
                    throw new GuardException('Refused: unknown relationship "' + parts[i] + '" on ' + current + '.');
                }
                List<Schema.SObjectType> targets = hop.getReferenceTo();
                for (Schema.SObjectType target : targets) {
                    if (isBlocked(target)) {
                        throw new GuardException(REFUSED);
                    }
                }
                if (targets.size() > 1) {
                    // Polymorphic: SOQL allows only fields of the Name object after this hop. Keep checking against it.
                    current = findObject('name');
                    if (current == null) {
                        throw new GuardException('Refused: cannot check the fields after the polymorphic relationship "' + parts[i] + '".');
                    }
                } else {
                    current = targets[0];
                }
            }
            String field = parts[parts.size() - 1];
            Schema.SObjectField fieldToken = current.getDescribe().fields.getMap().get(field.toLowerCase(LOCALE));
            if (fieldToken == null) {
                throw new GuardException('Refused: unknown field "' + field + '" on ' + current + '.');
            }
            checkFormula(current, fieldToken.getDescribe());
        }

        /** A formula field is refused when its formula reaches a blocked object or a blocked namespace. */
        private void checkFormula(Schema.SObjectType objectType, Schema.DescribeFieldResult field) {
            String formula = field.isCalculated() ? field.getCalculatedFormula() : null;
            if (String.isBlank(formula)) {
                return;
            }
            Matcher names = IDENTIFIER_PATTERN.matcher(formula);
            while (names.find()) {
                if (isBlockedField(names.group())) {
                    throw new GuardException(REFUSED);
                }
            }
            Matcher paths = FORMULA_PATH_PATTERN.matcher(formula);
            while (paths.find()) {
                List<String> parts = paths.group().split('\\.');
                Schema.SObjectType current = objectType;
                for (Integer i = 0; i < parts.size() - 1 && current != null; i++) {
                    Schema.DescribeFieldResult hop = relationshipsOf(current).get(parts[i].toLowerCase(LOCALE));
                    if (hop == null) {
                        break; // not a relationship (e.g. $User.Id or a function name)
                    }
                    List<Schema.SObjectType> targets = hop.getReferenceTo();
                    if (!targets.isEmpty() && anyBlocked(targets)) {
                        throw new GuardException(REFUSED);
                    }
                    current = targets.size() == 1 ? targets[0] : null;
                }
            }
        }

        private Boolean anyBlocked(List<Schema.SObjectType> targets) {
            for (Schema.SObjectType target : targets) {
                if (isBlocked(target)) {
                    return true;
                }
            }
            return false;
        }

        private String rebuild() {
            List<String> parts = new List<String>();
            for (Integer i = 0; i <= tokens.size(); i++) {
                if (insertBefore.containsKey(i)) {
                    parts.add(insertBefore.get(i));
                }
                if (i < tokens.size()) {
                    parts.add(replaceAt.containsKey(i) ? replaceAt.get(i) : tokens[i].text);
                }
            }
            return String.join(parts, ' ');
        }
    }
}
