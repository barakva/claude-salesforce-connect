/**
 * Optional MCP tool "Create or update a Salesforce record" for the custom hosted MCP server ClaudeMcpReadWrite
 * (claude-salesforce-connect). Creates one record, or updates one record by Id. It never deletes.
 * Writes only to an allowlist: the standard sales and service objects in WRITABLE_STANDARD, and custom objects
 * (__c). Uses the same block list as ClaudeMcpQueryTool (code floor + rules + Claude_MCP_Blocked_Object__mdt),
 * so Claude cannot write to a blocked object, set a field of a blocked namespace, or point a lookup at a blocked record.
 * Runs as the calling user (AccessLevel.USER_MODE: CRUD, FLS, sharing). Triggers, flows and validation rules run as usual.
 * Returns only the record Id, never field values, so it cannot be used to read blocked data.
 * Set this tool to "Needs approval" in Claude so a person confirms every change.
 * This is a guardrail for the Claude connector path, not a security boundary: see guides/security.md.
 * This class is global only because hosted MCP discovers global invocable methods.
 */
global with sharing class ClaudeMcpRecordTool {

    @TestVisible private static final Integer MAX_FIELDS = 50;
    @TestVisible private static final Integer MAX_JSON_CHARS = 100000;
    private static final String LOCALE = 'en_US';

    /**
     * Standard objects Claude may create or update. Everything else standard (users, permissions, sharing, teams,
     * files, setup, platform events) is refused. Custom objects (__c) are allowed unless blocked.
     * Edit this set to allow more standard objects in your org.
     */
    @TestVisible private static final Set<String> WRITABLE_STANDARD = new Set<String>{
        'account', 'contact', 'lead', 'opportunity', 'opportunitylineitem', 'opportunitycontactrole', 'case',
        'campaign', 'campaignmember', 'contract', 'order', 'orderitem', 'quote', 'quotelineitem', 'asset' };
    private static final Pattern ID_TOKEN = Pattern.compile('\\b[a-zA-Z0-9]{15}([a-zA-Z0-9]{3})?\\b');

    /** Tool input. */
    global class Request {
        @InvocableVariable(required=true label='Object API Name' description='API name of the object, e.g. Opportunity, Account, Contact, Lead, Case.')
        global String objectApiName;
        @InvocableVariable(label='Record Id' description='Id of the record to update. Leave empty to create a new record.')
        global String recordId;
        @InvocableVariable(required=true label='Fields JSON' description='JSON object of field API names to new values, e.g. {"StageName":"Negotiation","CloseDate":"2026-12-31","Amount":50000}. Dates as YYYY-MM-DD, date-times as ISO 8601 (2026-12-31T09:00:00Z), lookups as record Ids, null clears a field. At most 50 fields. Find field names with the query tool (FieldDefinition). Emails, meetings, tasks, Chatter, files and other objects the admin blocked cannot be written.')
        global String fieldsJson;
    }

    /** Tool output. */
    global class Result {
        @InvocableVariable(label='Success' description='True when the record was saved.')
        global Boolean success;
        @InvocableVariable(label='Message' description='Refusal reason, or the Salesforce error (validation rule, required field, access).')
        global String message;
        @InvocableVariable(label='Record Id' description='Id of the created or updated record.')
        global String recordId;
        @InvocableVariable(label='Action' description='created or updated.')
        global String action;
    }

    @TestVisible private class EditException extends Exception {}

    /**
     * Checks each request, then saves all creates in one DML and all updates in one DML (partial success).
     * @param requests one request per record (hosted MCP sends one)
     * @return one Result per request, in the same order; refusals and Salesforce errors are returned, never thrown
     */
    @InvocableMethod(label='Create or update a Salesforce record' description='Create one Salesforce record, or update one record by Id, as the signed-in user. Never deletes. Returns the record Id. Emails, meetings, tasks, Chatter, files and other objects the admin blocked cannot be written.' category='Claude MCP')
    global static List<Result> saveRecords(List<Request> requests) {
        List<Request> input = requests ?? new List<Request>();
        List<Result> results = new List<Result>();
        List<SObject> creates = new List<SObject>();
        List<Integer> createIndex = new List<Integer>();
        List<SObject> updates = new List<SObject>();
        List<Integer> updateIndex = new List<Integer>();
        for (Integer i = 0; i < input.size(); i++) {
            Result result = new Result();
            result.success = false;
            results.add(result);
            try {
                SObject record = buildRecord(input[i]);
                if (record.Id == null) {
                    result.action = 'created';
                    creates.add(record);
                    createIndex.add(i);
                } else {
                    result.action = 'updated';
                    updates.add(record);
                    updateIndex.add(i);
                }
            } catch (EditException e) {
                result.message = e.getMessage();
            } catch (ClaudeMcpQueryTool.GuardException e) {
                result.message = e.getMessage(); // empty block list: fail closed
            }
        }
        if (!creates.isEmpty()) {
            applySaveResults(results, createIndex, Database.insert(creates, false, AccessLevel.USER_MODE));
        }
        if (!updates.isEmpty()) {
            applySaveResults(results, updateIndex, Database.update(updates, false, AccessLevel.USER_MODE));
        }
        return results;
    }

    private static void applySaveResults(List<Result> results, List<Integer> index, List<Database.SaveResult> saves) {
        for (Integer i = 0; i < saves.size(); i++) {
            Result result = results[index[i]];
            if (saves[i].isSuccess()) {
                result.success = true;
                result.recordId = saves[i].getId();
                result.message = 'OK: record ' + result.action + '.';
            } else {
                List<String> errors = new List<String>();
                for (Database.Error error : saves[i].getErrors()) {
                    String fields = error.getFields().isEmpty() ? '' : ' (' + String.join(error.getFields(), ', ') + ')';
                    errors.add(error.getStatusCode() + ': ' + redactBlockedIds(error.getMessage()) + fields);
                }
                result.action = null;
                result.message = 'Salesforce did not save the record: ' + String.join(errors, '; ');
            }
        }
    }

    // ─── Checks ──────────────────────────────────────────────────────────

    @TestVisible
    private static SObject buildRecord(Request request) {
        if (request == null || String.isBlank(request.objectApiName)) {
            throw new EditException('Refused: objectApiName is required.');
        }
        Schema.SObjectType objectType = Schema.getGlobalDescribe().get(request.objectApiName.trim().toLowerCase(LOCALE));
        if (objectType == null) {
            throw new EditException('Refused: unknown object "' + request.objectApiName + '".');
        }
        Schema.DescribeSObjectResult objectDescribe = objectType.getDescribe();
        String objectName = objectDescribe.getName();
        Boolean writable = WRITABLE_STANDARD.contains(objectName.toLowerCase(LOCALE))
            || (objectName.endsWith('__c') && objectDescribe.isCustom() && !objectDescribe.isCustomSetting());
        if (!writable || ClaudeMcpQueryTool.isBlockedForClaude(objectName)) {
            throw new EditException('Refused: Claude cannot create or update ' + objectName + ' records.');
        }

        Boolean isUpdate = String.isNotBlank(request.recordId);
        SObject record;
        if (isUpdate) {
            Id recordId = toId(request.recordId.trim(), 'recordId');
            if (recordId.getSObjectType() != objectType) {
                throw new EditException('Refused: record ' + request.recordId + ' is not a ' + objectName + '.');
            }
            if (!objectDescribe.isUpdateable()) {
                throw new EditException('Refused: you cannot update ' + objectName + ' records.');
            }
            record = objectType.newSObject(recordId);
        } else {
            if (!objectDescribe.isCreateable()) {
                throw new EditException('Refused: you cannot create ' + objectName + ' records.');
            }
            record = objectType.newSObject();
        }

        Map<String, Object> values = parseFields(request.fieldsJson);
        Map<String, Schema.SObjectField> fieldMap = objectDescribe.fields.getMap();
        for (String key : values.keySet()) {
            if (ClaudeMcpQueryTool.isBlockedFieldForClaude(key)) {
                throw new EditException('Refused: field ' + key.trim() + ' belongs to a blocked package.');
            }
            Schema.SObjectField field = fieldMap.get(key.trim().toLowerCase(LOCALE));
            if (field == null) {
                throw new EditException('Refused: unknown field "' + key + '" on ' + objectName + '.');
            }
            Schema.DescribeFieldResult fieldDescribe = field.getDescribe();
            if (isUpdate ? !fieldDescribe.isUpdateable() : !fieldDescribe.isCreateable()) {
                throw new EditException('Refused: field ' + fieldDescribe.getName() + ' cannot be '
                    + (isUpdate ? 'updated' : 'set on create') + ' by you.');
            }
            record.put(field, convert(fieldDescribe, values.get(key)));
        }
        return record;
    }

    private static Map<String, Object> parseFields(String fieldsJson) {
        if (String.isBlank(fieldsJson)) {
            throw new EditException('Refused: fieldsJson is required.');
        }
        if (fieldsJson.length() > MAX_JSON_CHARS) {
            throw new EditException('Refused: fieldsJson is longer than ' + MAX_JSON_CHARS + ' characters.');
        }
        Object parsed;
        try {
            parsed = JSON.deserializeUntyped(fieldsJson);
        } catch (JSONException e) {
            throw new EditException('Refused: fieldsJson is not valid JSON.');
        }
        if (!(parsed instanceof Map<String, Object>)) {
            throw new EditException('Refused: fieldsJson must be a JSON object of field names to values.');
        }
        Map<String, Object> values = (Map<String, Object>) parsed;
        if (values.isEmpty()) {
            throw new EditException('Refused: fieldsJson has no fields.');
        }
        if (values.size() > MAX_FIELDS) {
            throw new EditException('Refused: more than ' + MAX_FIELDS + ' fields in one call.');
        }
        Set<String> seen = new Set<String>();
        for (String key : values.keySet()) {
            if (!seen.add(key.trim().toLowerCase(LOCALE))) {
                throw new EditException('Refused: field "' + key + '" appears twice.');
            }
        }
        return values;
    }

    /** Converts a JSON value to the field's Apex type. Lookups must point to records of allowed objects. */
    private static Object convert(Schema.DescribeFieldResult field, Object value) {
        String name = field.getName();
        if (value == null) {
            return null;
        }
        if (value instanceof Map<String, Object> || value instanceof List<Object>) {
            throw new EditException('Refused: ' + name + ' needs a single value, not an object or a list.');
        }
        String text = String.valueOf(value);
        try {
            switch on field.getType() {
                when REFERENCE {
                    for (Schema.SObjectType target : field.getReferenceTo()) {
                        if (ClaudeMcpQueryTool.isBlockedForClaude(target.getDescribe().getName())) {
                            throw new EditException('Refused: ' + name + ' can point to blocked records.');
                        }
                    }
                    Id target = toId(text, name);
                    Schema.SObjectType targetType = target.getSObjectType();
                    if (targetType == null || ClaudeMcpQueryTool.isBlockedForClaude(targetType.getDescribe().getName())) {
                        throw new EditException('Refused: ' + name + ' points to a blocked record.');
                    }
                    return target;
                }
                when ID {
                    throw new EditException('Refused: ' + name + ' cannot be set.');
                }
                when BOOLEAN {
                    if (value instanceof Boolean) {
                        return value;
                    }
                    if (text.equalsIgnoreCase('true') || text.equalsIgnoreCase('false')) {
                        return Boolean.valueOf(text);
                    }
                    throw new EditException('Refused: ' + name + ' needs true or false.');
                }
                when DATE {
                    return Date.valueOf(text.left(10));
                }
                when DATETIME {
                    return (Datetime) JSON.deserialize('"' + text.replace('"', '') + '"', Datetime.class);
                }
                when TIME {
                    List<String> parts = text.split(':');
                    return Time.newInstance(Integer.valueOf(parts[0]), Integer.valueOf(parts[1]),
                        parts.size() > 2 ? Integer.valueOf(parts[2].left(2)) : 0, 0);
                }
                when INTEGER {
                    return wholeNumber(text).intValue();
                }
                when LONG {
                    return wholeNumber(text).longValue();
                }
                when DOUBLE, CURRENCY, PERCENT {
                    return Decimal.valueOf(text);
                }
                when BASE64, ADDRESS, LOCATION, COMPLEXVALUE, ANYTYPE, DATACATEGORYGROUPREFERENCE, ENCRYPTEDSTRING {
                    throw new EditException('Refused: ' + name + ' (' + field.getType() + ') cannot be set through Claude.');
                }
                when else {
                    return text; // string, textarea, picklist, multipicklist, email, phone, url, combobox
                }
            }
        } catch (EditException e) {
            throw e;
        } catch (ClaudeMcpQueryTool.GuardException e) {
            throw e;
        } catch (Exception e) {
            throw new EditException('Refused: "' + text.abbreviate(50) + '" is not a valid value for ' + name + ' (' + field.getType() + ').');
        }
    }

    /** Accepts 5, "5", 5.0 and 1e3; refuses 5.5. */
    private static Decimal wholeNumber(String text) {
        Decimal whole = Decimal.valueOf(text);
        if (whole != whole.setScale(0, System.RoundingMode.DOWN)) {
            throw new EditException('Refused: a whole number is needed, not ' + text + '.');
        }
        return whole;
    }

    /** Replaces Ids of blocked records in Salesforce error text (from triggers, flows, validation rules). */
    @TestVisible
    private static String redactBlockedIds(String text) {
        if (String.isBlank(text)) {
            return text;
        }
        Matcher matcher = ID_TOKEN.matcher(text);
        String result = text;
        while (matcher.find()) {
            String token = matcher.group();
            try {
                Schema.SObjectType tokenType = Id.valueOf(token).getSObjectType();
                if (tokenType != null && ClaudeMcpQueryTool.isBlockedForClaude(tokenType.getDescribe().getName())) {
                    result = result.replace(token, '[blocked record]');
                }
            } catch (Exception e) {
                continue; // not an Id
            }
        }
        return result;
    }

    private static Id toId(String text, String what) {
        try {
            return Id.valueOf(text);
        } catch (Exception e) {
            throw new EditException('Refused: ' + what + ' is not a valid record Id.');
        }
    }
}
