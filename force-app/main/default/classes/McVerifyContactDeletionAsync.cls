/**
 * @description       : Verifies asynchronous Marketing Cloud
 *                      GDPR contact deletion operations.
 * @last modified on  : 2026-11-27
 */
public with sharing class McVerifyContactDeletionAsync
    implements Queueable, Database.AllowsCallouts {

    private static final String BASE_URL =
        'callout:MarketingCloudInteg';

    private static final String ENDPOINT =
        '/contacts/v1/contacts/actions/delete/status?operationID=';

    private static final Integer MAX_OPERATIONS = 10;
    private static final Integer MAX_RECORDS = 2000;

    public void execute(QueueableContext context) {

        if (!isExecutionAllowed()) {
            return;
        }

        List<GDPR_Deletion_Queue__c> queueRecords = [
            SELECT Id,
                   MarketingCloudOperationId__c,
                   MarketingCloudStatus__c,
                   MarketingCloudSubmittedDate__c,
                   MarketingCloudDeletedDate__c,
                   ErrorMessage__c
            FROM GDPR_Deletion_Queue__c
            WHERE DeleteFromMarketingCloud__c = true
            AND MarketingCloudStatus__c = 'Submitted'
            AND MarketingCloudOperationId__c != null
            ORDER BY LastModifiedDate ASC, Id ASC
            LIMIT :MAX_RECORDS
        ];

        if (queueRecords.isEmpty()) {
            return;
        }

        Map<String, List<GDPR_Deletion_Queue__c>>
            recordsByOperation =
                new Map<String, List<GDPR_Deletion_Queue__c>>();

        List<String> operationIds = new List<String>();

        for (GDPR_Deletion_Queue__c record : queueRecords) {

            String operationId =
                record.MarketingCloudOperationId__c;

            if (!recordsByOperation.containsKey(operationId)) {

                if (operationIds.size() >= MAX_OPERATIONS) {
                    continue;
                }

                operationIds.add(operationId);

                recordsByOperation.put(
                    operationId,
                    new List<GDPR_Deletion_Queue__c>()
                );
            }

            recordsByOperation.get(operationId).add(record);
        }

        List<GDPR_Deletion_Queue__c> updates =
            new List<GDPR_Deletion_Queue__c>();

        // Perform all callouts before any DML.
        for (String operationId : operationIds) {

            VerificationResult result =
                verifyOperation(operationId);

            for (
                GDPR_Deletion_Queue__c record :
                recordsByOperation.get(operationId)
            ) {

                GDPR_Deletion_Queue__c updateRecord =
                    new GDPR_Deletion_Queue__c(
                        Id = record.Id
                    );

                if (result.status == 'Deleted') {

                    updateRecord.MarketingCloudStatus__c =
                        'Deleted';

                    updateRecord.MarketingCloudDeletedDate__c =
                        System.now();

                    updates.add(updateRecord);

                } else if (result.status == 'Failed') {

                    updateRecord.MarketingCloudStatus__c =
                        'Failed';

                    updateRecord.ErrorMessage__c =
                        result.message;

                    updates.add(updateRecord);

                } else {

                    // Rotate checked records to the back of the queue.
                    // Never authorize another delete request.
                    updateRecord.MarketingCloudStatus__c = 'Submitted';
                    if (String.isNotBlank(result.message)) {
                        updateRecord.ErrorMessage__c = result.message;
                    }

                    updates.add(updateRecord);
                }
            }
        }

        if (!updates.isEmpty()) {

            Database.SaveResult[] saveResults =
                Database.update(updates, false);

            for (Integer i = 0; i < saveResults.size(); i++) {

                if (!saveResults[i].isSuccess()) {

                    for (
                        Database.Error error :
                        saveResults[i].getErrors()
                    ) {

                        System.debug(
                            LoggingLevel.ERROR,
                            'GDPR verification update failed. ' +
                            'QueueId=' + updates[i].Id +
                            ', Error=' + error.getMessage()
                        );
                    }
                }
            }
        }
    }

    // ============================================================
    // ENVIRONMENT AND CONFIGURATION
    // ============================================================

    private Boolean isExecutionAllowed() {

        // Unit tests use mocked HTTP responses.
        if (Test.isRunningTest()) {
            return true;
        }

        Organization org = [
            SELECT IsSandbox
            FROM Organization
            LIMIT 1
        ];

        if (org.IsSandbox) {

            System.debug(
                LoggingLevel.WARN,
                'MC deletion verification blocked in sandbox.'
            );

            return false;
        }

        GDPR_Cleanup_Setting__mdt settings =
            GDPR_Cleanup_Setting__mdt.getInstance(
                'LeadCleanup'
            );

        if (
            settings == null ||
            settings.Enabled__c != true ||
            settings.DryRun__c != false
        ) {

            System.debug(
                LoggingLevel.WARN,
                'MC deletion verification disabled.'
            );

            return false;
        }

        return true;
    }

    // ============================================================
    // MARKETING CLOUD API
    // ============================================================

    private VerificationResult verifyOperation(
        String operationId
    ) {

        VerificationResult result =
            new VerificationResult();

        try {

            if (
                String.isBlank(operationId) ||
                !Pattern.matches(
                    '^[1-9][0-9]*$',
                    operationId
                )
            ) {

                result.message =
                    'Invalid MC Operation ID: ' +
                    operationId;

                return result;
            }

            HttpRequest request = new HttpRequest();

            request.setMethod('GET');

            request.setEndpoint(
                BASE_URL + ENDPOINT +
                EncodingUtil.urlEncode(
                    operationId,
                    'UTF-8'
                )
            );

            request.setHeader(
                'Accept',
                'application/json'
            );

            request.setTimeout(10000);

            HttpResponse response =
                new Http().send(request);

            if (response.getStatusCode() != 200) {

                result.message =
                    'MC verification HTTP error: ' +
                    response.getStatusCode() +
                    '. Operation ID: ' +
                    operationId;

                return result;
            }

            Map<String, Object> responseBody =
                (Map<String, Object>)
                JSON.deserializeUntyped(
                    response.getBody()
                );

            Map<String, Object> operation =
                (Map<String, Object>)
                responseBody.get('operation');

            if (operation == null) {

                result.message =
                    'MC verification response missing operation.';

                return result;
            }

            String returnedOperationId =
                String.valueOf(
                    operation.get('operationID')
                );

            if (returnedOperationId != operationId) {

                result.message =
                    'MC verification Operation ID mismatch.';

                return result;
            }

            String operationStatus =
                String.valueOf(
                    operation.get('status')
                );

            System.debug(
                LoggingLevel.INFO,
                'MC Operation ID=' + operationId +
                ', Status=' + operationStatus
            );

            if (
                operationStatus == 'Failed' ||
                operationStatus == 'Cancelled' ||
                operationStatus == 'CompletedWithErrors'
            ) {

                result.status = 'Failed';

                result.message =
                    'MC deletion operation requires review. ' +
                    'Operation ID: ' + operationId +
                    ', Status: ' + operationStatus;

                return result;
            }

            if (responseBody.get('hasErrors') != false ||
                operation.get('errorsOccurredInBatchProcess') != false) {
                result.message = 'MC reports errors or missing error flags. Review operation ' + operationId;
                return result;
            }

            if (operationStatus != 'Completed') {
                return result;
            }

            if (operation.get('lastProcessedMilestone') != 'Completed' ||
                operation.get('deleteType') != 'ContactAndAttributes') {
                result.message = 'MC deletion milestone or type not confirmed.';
                return result;
            }

            Object expectedCount = operation.get('expectedListCount');
            Object actualCount = operation.get('actualListCount');
            if (expectedCount == null || actualCount == null ||
                Decimal.valueOf(String.valueOf(expectedCount)) <= 0 ||
                Decimal.valueOf(String.valueOf(expectedCount)) !=
                    Decimal.valueOf(String.valueOf(actualCount))) {
                result.message = 'MC deletion list counts missing or inconsistent.';
                return result;
            }

            List<Object> backgroundOperations = (List<Object>)
                responseBody.get('backgroundOperationsSummary');

            if (backgroundOperations == null || backgroundOperations.isEmpty()) {
                return result;
            }

            for (Object item : backgroundOperations) {
                Map<String, Object> background = (Map<String, Object>) item;
                if (background == null ||
                    String.valueOf(background.get('listDeleteOperationID')) != operationId) {
                    result.message = 'MC background operation ID mismatch.';
                    return result;
                }
                if (background.get('backgroundOperationStatusID') != 'Completed' ||
                    background.get('completedDate') == null ||
                    String.isBlank(String.valueOf(background.get('completedDate')))) {
                    result.message = 'MC background deletion not confirmed.';
                    return result;
                }
            }

            result.status = 'Deleted';
            return result;

        } catch (Exception e) {

            result.message =
                'MC verification error. ' +
                'Operation ID: ' + operationId +
                ', Error: ' + e.getMessage();

            System.debug(
                LoggingLevel.ERROR,
                result.message
            );
        }

        return result;
    }

    // ============================================================
    // RESPONSE MODEL
    // ============================================================

    private class VerificationResult {

        public String status = 'Submitted';
        public String message;
    }
}