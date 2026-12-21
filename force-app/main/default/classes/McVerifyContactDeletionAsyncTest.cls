/**
 * @description       : Tests asynchronous verification of
 *                      Marketing Cloud GDPR contact deletion.
 * @last modified on  : 2026-11-27
 */
@IsTest
private class McVerifyContactDeletionAsyncTest {

    // Completed is verified in PROD; Failed is a synthetic negative test.
    private static final String COMPLETED_STATUS = 'Completed';
    private static final String FAILED_STATUS = 'Failed';

    // ============================================================
    // TEST DATA
    // ============================================================

    private static GDPR_Deletion_Queue__c createQueueRecord(
        String leadId,
        String operationId,
        String status,
        Boolean deleteFromMc
    ) {

        GDPR_Deletion_Queue__c record =
            new GDPR_Deletion_Queue__c(
                ExternalKey__c = leadId,
                LeadId__c = leadId,
                Email__c = 'gdpr-test@example.com',
                DeleteFromSalesforce__c = false,
                DeleteFromMarketingCloud__c = deleteFromMc,
                SalesforceStatus__c = 'Retained',
                MarketingCloudStatus__c = status,
                MarketingCloudOperationId__c = operationId,
                MarketingCloudSubmittedDate__c =
                    System.now().addHours(-2),
                DeletionReason__c = 'ApprovedAfter1Day'
            );

        insert record;

        return record;
    }

    private static GDPR_Deletion_Queue__c getQueueRecord(
        Id recordId
    ) {

        return [
            SELECT Id,
                   MarketingCloudStatus__c,
                   MarketingCloudOperationId__c,
                   MarketingCloudSubmittedDate__c,
                   MarketingCloudDeletedDate__c,
                   ErrorMessage__c
            FROM GDPR_Deletion_Queue__c
            WHERE Id = :recordId
        ];
    }

    private static void runVerification(
        HttpCalloutMock mock
    ) {

        Test.setMock(
            HttpCalloutMock.class,
            mock
        );

        Test.startTest();

        System.enqueueJob(
            new McVerifyContactDeletionAsync()
        );

        Test.stopTest();
    }

    // ============================================================
    // RESPONSE HELPERS
    // ============================================================

    private static String createResponse(
        String operationId,
        String operationStatus,
        String backgroundStatus
    ) {

        Map<String, Object> operation = new Map<String, Object>{
            'operationID' => Long.valueOf(operationId),
            'status' => operationStatus,
            'lastProcessedMilestone' => 'Completed',
            'deleteType' => 'ContactAndAttributes',
            'expectedListCount' => 1,
            'actualListCount' => 1,
            'errorsOccurredInBatchProcess' => false
        };
        Map<String, Object> response = new Map<String, Object>{
            'operation' => operation,
            'hasErrors' => false,
            'resultMessages' => new List<Object>()
        };
        if (backgroundStatus != null) {
            response.put('backgroundOperationsSummary', new List<Object>{
                new Map<String, Object>{
                    'backgroundOperationID' => 10007,
                    'backgroundOperationStatusID' => backgroundStatus,
                    'listDeleteOperationID' => Long.valueOf(operationId),
                    'completedDate' => '2026-11-12T10:10:23.4667'
                }
            });
        }

        return JSON.serialize(response);
    }

    // ============================================================
    // HTTP MOCKS
    // ============================================================

    private class VerificationMock
        implements HttpCalloutMock {

        private Integer statusCode;
        private String responseBody;
        private String expectedOperationId;

        VerificationMock(
            Integer statusCode,
            String responseBody,
            String expectedOperationId
        ) {

            this.statusCode = statusCode;
            this.responseBody = responseBody;
            this.expectedOperationId = expectedOperationId;
        }

        public HttpResponse respond(HttpRequest request) {

            System.assertEquals(
                'GET',
                request.getMethod()
            );

            System.assertEquals(
                'callout:MarketingCloudInteg' +
                '/contacts/v1/contacts/actions/delete/status' +
                '?operationID=' + expectedOperationId,
                request.getEndpoint()
            );

            HttpResponse response = new HttpResponse();

            response.setStatusCode(statusCode);

            response.setHeader(
                'Content-Type',
                'application/json'
            );

            response.setBody(responseBody);

            return response;
        }
    }

    private class TimeoutMock
        implements HttpCalloutMock {

        public HttpResponse respond(HttpRequest request) {

            throw new CalloutException(
                'Simulated Marketing Cloud timeout.'
            );
        }
    }

    private class NoCalloutExpectedMock
        implements HttpCalloutMock {

        public HttpResponse respond(HttpRequest request) {

            System.assert(
                false,
                'No Marketing Cloud callout should be made.'
            );

            return new HttpResponse();
        }
    }

    private class SingleOperationMock
        implements HttpCalloutMock {

        private Integer callCount = 0;

        public HttpResponse respond(HttpRequest request) {

            callCount++;

            System.assertEquals(
                1,
                callCount,
                'Only one callout per Operation ID is allowed.'
            );

            System.assertEquals(
                'GET',
                request.getMethod()
            );

            System.assert(
                request.getEndpoint().endsWith(
                    '?operationID=12345'
                )
            );

            HttpResponse response = new HttpResponse();

            response.setStatusCode(200);

            response.setBody(
                '{"operation":{' +
                '"operationID":12345,' +
                '"status":"Processing"}}'
            );

            return response;
        }
    }

    // ============================================================
    // 1. OPERATION STILL PROCESSING
    // ============================================================

    @IsTest
    static void testOperationStillProcessing() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000001AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '12345',
                    'Processing',
                    null
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // ============================================================
    // 2. COMPLETED WITHOUT BACKGROUND SUMMARY
    // ============================================================

    @IsTest
    static void testCompletedWithoutBackgroundSummary() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000002AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '12345',
                    'Completed',
                    null
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c,
            'Completed alone must not confirm deletion.'
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // ============================================================
    // 3. UNKNOWN BACKGROUND STATUS
    // ============================================================

    @IsTest
    static void testUnknownBackgroundStatus() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000003AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '12345',
                    'Completed',
                    '99999'
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c,
            'Unknown background status must not confirm deletion.'
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // ============================================================
    // 4. OPERATION FAILED
    // ============================================================

    @IsTest
    static void testOperationFailed() {

        assertFailedOperation('Failed');
    }

    // ============================================================
    // 5. OPERATION CANCELLED
    // ============================================================

    @IsTest
    static void testOperationCancelled() {

        assertFailedOperation('Cancelled');
    }

    // ============================================================
    // 6. COMPLETED WITH ERRORS
    // ============================================================

    @IsTest
    static void testCompletedWithErrors() {

        assertFailedOperation('CompletedWithErrors');
    }

    private static void assertFailedOperation(
        String operationStatus
    ) {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000004AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '12345',
                    operationStatus,
                    null
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Failed',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.ErrorMessage__c
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // ============================================================
    // 7. HTTP 500
    // ============================================================

    @IsTest
    static void testHttp500KeepsSubmitted() {

        assertHttpError(500);
    }

    // ============================================================
    // 8. HTTP 401
    // ============================================================

    @IsTest
    static void testHttp401KeepsSubmitted() {

        assertHttpError(401);
    }

    // ============================================================
    // 9. HTTP 404
    // ============================================================

    @IsTest
    static void testHttp404KeepsSubmitted() {

        assertHttpError(404);
    }

    private static void assertHttpError(
        Integer statusCode
    ) {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000005AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                statusCode,
                '{"message":"Simulated HTTP error"}',
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.ErrorMessage__c
        );

        System.assert(
            result.ErrorMessage__c.contains(
                String.valueOf(statusCode)
            )
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // ============================================================
    // 10. TIMEOUT
    // ============================================================

    @IsTest
    static void testTimeoutKeepsSubmitted() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000006AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(new TimeoutMock());

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.ErrorMessage__c
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // ============================================================
    // 11. INVALID JSON
    // ============================================================

    @IsTest
    static void testInvalidJsonKeepsSubmitted() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000007AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                'Invalid JSON response',
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.ErrorMessage__c
        );
    }

    // ============================================================
    // 12. MISSING OPERATION
    // ============================================================

    @IsTest
    static void testMissingOperation() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000008AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                '{}',
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.ErrorMessage__c
        );
    }

    // ============================================================
    // 13. OPERATION ID MISMATCH
    // ============================================================

    @IsTest
    static void testOperationIdMismatch() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000009AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '67890',
                    'Completed',
                    COMPLETED_STATUS
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assert(
            result.ErrorMessage__c.contains('mismatch')
        );
    }

    // ============================================================
    // 14. INVALID OPERATION ID
    // ============================================================

    @IsTest
    static void testInvalidOperationId() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000010AAA',
                'INVALID',
                'Submitted',
                true
            );

        runVerification(
            new NoCalloutExpectedMock()
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assert(
            result.ErrorMessage__c.contains(
                'Invalid MC Operation ID'
            )
        );
    }

    // ============================================================
    // 15. IGNORE NON-ELIGIBLE RECORDS
    // ============================================================

    @IsTest
    static void testIgnoresNonEligibleRecords() {

        GDPR_Deletion_Queue__c pending =
            createQueueRecord(
                '00Q000000000011AAA',
                '12345',
                'Pending',
                true
            );

        GDPR_Deletion_Queue__c dryRun =
            createQueueRecord(
                '00Q000000000012AAA',
                '12345',
                'DryRun',
                true
            );

        GDPR_Deletion_Queue__c deleted =
            createQueueRecord(
                '00Q000000000013AAA',
                '12345',
                'Deleted',
                true
            );

        GDPR_Deletion_Queue__c failed =
            createQueueRecord(
                '00Q000000000014AAA',
                '12345',
                'Failed',
                true
            );

        GDPR_Deletion_Queue__c notMarked =
            createQueueRecord(
                '00Q000000000015AAA',
                '12345',
                'Submitted',
                false
            );

        GDPR_Deletion_Queue__c missingOperationId =
            createQueueRecord(
                '00Q000000000016AAA',
                null,
                'Submitted',
                true
            );

        runVerification(
            new NoCalloutExpectedMock()
        );

        System.assertEquals(
            'Pending',
            getQueueRecord(pending.Id)
                .MarketingCloudStatus__c
        );

        System.assertEquals(
            'DryRun',
            getQueueRecord(dryRun.Id)
                .MarketingCloudStatus__c
        );

        System.assertEquals(
            'Deleted',
            getQueueRecord(deleted.Id)
                .MarketingCloudStatus__c
        );

        System.assertEquals(
            'Failed',
            getQueueRecord(failed.Id)
                .MarketingCloudStatus__c
        );

        System.assertEquals(
            'Submitted',
            getQueueRecord(notMarked.Id)
                .MarketingCloudStatus__c
        );

        System.assertEquals(
            'Submitted',
            getQueueRecord(missingOperationId.Id)
                .MarketingCloudStatus__c
        );
    }

    // ============================================================
    // 16. MULTIPLE RECORDS WITH SAME OPERATION ID
    // ============================================================

    @IsTest
    static void testMultipleRecordsSameOperation() {

        GDPR_Deletion_Queue__c first =
            createQueueRecord(
                '00Q000000000017AAA',
                '12345',
                'Submitted',
                true
            );

        GDPR_Deletion_Queue__c second =
            createQueueRecord(
                '00Q000000000018AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new SingleOperationMock()
        );

        System.assertEquals(
            'Submitted',
            getQueueRecord(first.Id)
                .MarketingCloudStatus__c
        );

        System.assertEquals(
            'Submitted',
            getQueueRecord(second.Id)
                .MarketingCloudStatus__c
        );
    }

    // ============================================================
    // 17. EMPTY QUEUE
    // ============================================================

    @IsTest
    static void testEmptyQueue() {

        runVerification(
            new NoCalloutExpectedMock()
        );

        System.assertEquals(
            0,
            [SELECT COUNT() FROM GDPR_Deletion_Queue__c]
        );
    }

    // ============================================================
    // 18. CONFIRMED BACKGROUND DELETION
    // ============================================================

    @IsTest
    static void testConfirmedBackgroundDeletion() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000019AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '12345',
                    'Completed',
                    COMPLETED_STATUS
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Deleted',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );

        System.assertEquals(
            '12345',
            result.MarketingCloudOperationId__c
        );

        System.assertEquals(
            record.MarketingCloudSubmittedDate__c,
            result.MarketingCloudSubmittedDate__c
        );
    }

    // ============================================================
    // 19. UNVERIFIED BACKGROUND FAILURE
    // ============================================================

    @IsTest
    static void testBackgroundFailureKeepsSubmitted() {

        GDPR_Deletion_Queue__c record =
            createQueueRecord(
                '00Q000000000020AAA',
                '12345',
                'Submitted',
                true
            );

        runVerification(
            new VerificationMock(
                200,
                createResponse(
                    '12345',
                    'Completed',
                    FAILED_STATUS
                ),
                '12345'
            )
        );

        GDPR_Deletion_Queue__c result =
            getQueueRecord(record.Id);

        System.assertEquals(
            'Submitted',
            result.MarketingCloudStatus__c
        );

        System.assertNotEquals(
            null,
            result.ErrorMessage__c
        );

        System.assertEquals(
            null,
            result.MarketingCloudDeletedDate__c
        );
    }

    // Additional negative tests based on the production response schema.
    private static void assertUnconfirmedResponse(String section, String field, Object value) {
        GDPR_Deletion_Queue__c record = createQueueRecord(
            '00Q000000000021AAA', '12345', 'Submitted', true
        );
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(
            createResponse('12345', 'Completed', COMPLETED_STATUS)
        );
        if (section == 'root') {
            body.put(field, value);
        } else if (section == 'operation') {
            ((Map<String, Object>) body.get('operation')).put(field, value);
        } else {
            List<Object> backgrounds = (List<Object>) body.get('backgroundOperationsSummary');
            Map<String, Object> background = (Map<String, Object>) backgrounds[0];
            if (section == 'secondBackground') {
                Map<String, Object> second = background.clone();
                second.put(field, value);
                backgrounds.add(second);
            } else {
                background.put(field, value);
            }
        }
        runVerification(new VerificationMock(200, JSON.serialize(body), '12345'));
        GDPR_Deletion_Queue__c result = getQueueRecord(record.Id);
        System.assertEquals('Submitted', result.MarketingCloudStatus__c, field);
        System.assertEquals(null, result.MarketingCloudDeletedDate__c, field);
    }

    @IsTest
    static void testApiHasErrors() {
        assertUnconfirmedResponse('root', 'hasErrors', true);
    }

    @IsTest
    static void testMissingErrorFlag() {
        assertUnconfirmedResponse('root', 'hasErrors', null);
    }

    @IsTest
    static void testBatchErrors() {
        assertUnconfirmedResponse('operation', 'errorsOccurredInBatchProcess', true);
    }

    @IsTest
    static void testWrongMilestone() {
        assertUnconfirmedResponse('operation', 'lastProcessedMilestone', 'Processing');
    }

    @IsTest
    static void testWrongDeleteType() {
        assertUnconfirmedResponse('operation', 'deleteType', 'AttributesOnly');
    }

    @IsTest
    static void testCountMismatch() {
        assertUnconfirmedResponse('operation', 'actualListCount', 2);
    }

    @IsTest
    static void testZeroCount() {
        assertUnconfirmedResponse('operation', 'expectedListCount', 0);
    }

    @IsTest
    static void testMissingCount() {
        assertUnconfirmedResponse('operation', 'actualListCount', null);
    }

    @IsTest
    static void testEmptyBackgroundArray() {
        assertUnconfirmedResponse('root', 'backgroundOperationsSummary', new List<Object>());
    }

    @IsTest
    static void testWrongBackgroundId() {
        assertUnconfirmedResponse('background', 'listDeleteOperationID', 67890);
    }

    @IsTest
    static void testMissingCompletedDate() {
        assertUnconfirmedResponse('background', 'completedDate', null);
    }

    @IsTest
    static void testSecondBackgroundProcessing() {
        assertUnconfirmedResponse('secondBackground', 'backgroundOperationStatusID', 'Processing');
    }

    @IsTest
    static void testMalformedBackground() {
        assertUnconfirmedResponse('root', 'backgroundOperationsSummary', new Map<String, Object>());
    }
}
