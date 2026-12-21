/**
 * Tests submission of reserved GDPR contact deletions.
 * All Marketing Cloud requests are mocked.
 */
@IsTest
private class McSubmitGdprDeletionAsyncTest {
    private static final String KEY = '00Q000000000001AAA';

    private class DeleteMock implements HttpCalloutMock {
        private Integer code;
        private String body;
        private Boolean timeout;
        DeleteMock(Integer code, String body, Boolean timeout) {
            this.code = code;
            this.body = body;
            this.timeout = timeout;
        }
        public HttpResponse respond(HttpRequest req) {
            System.assertEquals('POST', req.getMethod());
            System.assertEquals('callout:MarketingCloudInteg/contacts/v1/contacts/actions/delete?type=keys', req.getEndpoint());
            Map<String,Object> payload = (Map<String,Object>)JSON.deserializeUntyped(req.getBody());
            System.assertEquals('ContactAndAttributes', payload.get('DeleteOperationType'));
            List<Object> keys = (List<Object>)payload.get('values');
            System.assertEquals(1, keys.size());
            System.assertEquals(KEY, keys[0]);
            if (timeout) throw new CalloutException('Read timed out');
            HttpResponse res = new HttpResponse();
            res.setStatusCode(code);
            res.setBody(body);
            return res;
        }
    }
    private class NoCalloutMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            System.assert(false, 'No callout expected');
            return new HttpResponse();
        }
    }
    private static GDPR_Deletion_Queue__c makeRow(String key, String status, String token, Boolean eligible) {
        GDPR_Deletion_Queue__c row = new GDPR_Deletion_Queue__c(
            ExternalKey__c = key, LeadId__c = key,
            Email__c = 'gdpr-test@example.com',
            SalesforceStatus__c = 'Retained', DeleteFromSalesforce__c = false,
            DeletionReason__c = 'ApprovedAfter1Day',
            MarketingCloudStatus__c = status, DeleteFromMarketingCloud__c = eligible,
            MarketingCloudSubmissionToken__c = token,
            MarketingCloudReservedDate__c = System.now().addMinutes(-5));
        insert row;
        return row;
    }
    private static String enqueue() {
        Id jobId = System.enqueueJob(new McSubmitGdprDeletionAsync());
        String token = String.valueOf(jobId);
        insert new Callout__c(
            JobId__c = token,
            Type__c = 'Marketing Cloud - Delete contacts',
            Status__c = 'Queued'
        );
        return token;
    }
    private static GDPR_Deletion_Queue__c readRow(Id rowId) {
        return [SELECT MarketingCloudStatus__c, MarketingCloudOperationId__c,
            MarketingCloudSubmittedDate__c, MarketingCloudDeletedDate__c,
            MarketingCloudSubmissionToken__c, MarketingCloudReservedDate__c, ErrorMessage__c
            FROM GDPR_Deletion_Queue__c WHERE Id = :rowId];
    }
    private static Callout__c readLog(String token) {
        return [SELECT Status__c, Request__c, Response__c, Code__c, ErrorLog__c
            FROM Callout__c WHERE JobId__c = :token LIMIT 1];
    }
    private static void assertSubmission(Integer code, String body, Boolean timeout, Boolean success) {
        Test.setMock(HttpCalloutMock.class, new DeleteMock(code, body, timeout));
        Test.startTest();
        String token = enqueue();
        GDPR_Deletion_Queue__c row = makeRow(KEY, 'Submitting', token, true);
        Test.stopTest();
        GDPR_Deletion_Queue__c result = readRow(row.Id);
        Callout__c logRecord = readLog(token);
        System.assertEquals(token, result.MarketingCloudSubmissionToken__c);
        System.assertEquals(row.MarketingCloudReservedDate__c, result.MarketingCloudReservedDate__c);
        System.assertEquals(null, result.MarketingCloudDeletedDate__c);
        System.assertEquals(success ? 'Submitted' : 'Failed', result.MarketingCloudStatus__c);
        System.assertEquals(success ? 'OK' : 'Failed', logRecord.Status__c);
        System.assert(logRecord.Request__c.contains(KEY));
        if (success) {
            System.assertEquals('12345', result.MarketingCloudOperationId__c);
            System.assertNotEquals(null, result.MarketingCloudSubmittedDate__c);
            System.assertEquals(null, result.ErrorMessage__c);
        } else {
            System.assertEquals(null, result.MarketingCloudOperationId__c);
            System.assertEquals(null, result.MarketingCloudSubmittedDate__c);
            System.assertNotEquals(null, result.ErrorMessage__c);
            System.assertNotEquals(null, logRecord.ErrorLog__c);
        }
        if (!timeout) System.assertEquals(String.valueOf(code), logRecord.Code__c);
    }
    @IsTest static void testSuccess200() {
        assertSubmission(200, '{"operationInitiated":true,"operationID":12345}', false, true);
    }
    @IsTest static void testSuccess201() {
        assertSubmission(201, '{"operationInitiated":true,"operationID":12345}', false, true);
    }
    @IsTest static void testSuccess202() {
        assertSubmission(202, '{"operationInitiated":true,"operationID":12345}', false, true);
    }
    @IsTest static void testHttp500() {
        assertSubmission(500, '{}', false, false);
    }
    @IsTest static void testHttp401() {
        assertSubmission(401, '{}', false, false);
    }
    @IsTest static void testMissingOperationId() {
        assertSubmission(200, '{"operationInitiated":true}', false, false);
    }
    @IsTest static void testNotInitiated() {
        assertSubmission(200, '{"operationInitiated":false,"operationID":12345}', false, false);
    }
    @IsTest static void testInvalidJson() {
        assertSubmission(200, 'not-json', false, false);
    }
    @IsTest static void testInvalidOperationId() {
        assertSubmission(200, '{"operationInitiated":true,"operationID":"invalid"}', false, false);
    }
    @IsTest static void testZeroOperationId() {
        assertSubmission(200, '{"operationInitiated":true,"operationID":0}', false, false);
    }
    @IsTest static void testTimeout() {
        assertSubmission(200, '{}', true, false);
    }
    @IsTest static void testIgnoresOtherReservationsAndStatuses() {
        Test.setMock(HttpCalloutMock.class, new DeleteMock(200, '{"operationInitiated":true,"operationID":12345}', false));
        Test.startTest();
        String token = enqueue();
        GDPR_Deletion_Queue__c eligible = makeRow(KEY, 'Submitting', token, true);
        GDPR_Deletion_Queue__c other = makeRow('00Q000000000002AAA', 'Submitting', 'other-job', true);
        GDPR_Deletion_Queue__c pending = makeRow('00Q000000000003AAA', 'Pending', token, true);
        GDPR_Deletion_Queue__c dry = makeRow('00Q000000000004AAA', 'DryRun', token, true);
        GDPR_Deletion_Queue__c excluded = makeRow('00Q000000000005AAA', 'Submitting', token, false);
        GDPR_Deletion_Queue__c submitted = makeRow('00Q000000000006AAA', 'Submitted', token, true);
        Test.stopTest();
        System.assertEquals('Submitted', readRow(eligible.Id).MarketingCloudStatus__c);
        System.assertEquals('Submitting', readRow(other.Id).MarketingCloudStatus__c);
        System.assertEquals('Pending', readRow(pending.Id).MarketingCloudStatus__c);
        System.assertEquals('DryRun', readRow(dry.Id).MarketingCloudStatus__c);
        System.assertEquals('Submitting', readRow(excluded.Id).MarketingCloudStatus__c);
        System.assertEquals('Submitted', readRow(submitted.Id).MarketingCloudStatus__c);
        System.assertEquals(null, readRow(submitted.Id).MarketingCloudOperationId__c);
    }
    @IsTest static void testEmptyReservation() {
        Test.setMock(HttpCalloutMock.class, new NoCalloutMock());
        Test.startTest();
        String token = enqueue();
        Test.stopTest();
        Callout__c logRecord = readLog(token);
        System.assertEquals('OK', logRecord.Status__c);
        System.assertEquals(null, logRecord.Request__c);
    }
}
