/**
 * Submits only GDPR rows reserved for this Queueable job.
 * Never automatically retries an ambiguous Contact Delete request.
 */
public with sharing class McSubmitGdprDeletionAsync implements Queueable, Database.AllowsCallouts {
    private static final String BASE_URL = 'callout:MarketingCloudInteg';
    private static final String ENDPOINT = '/contacts/v1/contacts/actions/delete?type=keys';

    public void execute(QueueableContext context) {
        Id jobId = context.getJobId();
        String token = String.valueOf(jobId);

        List<Callout__c> callouts = [
            SELECT Id, Status__c, Request__c, Response__c,
                Path__c, Code__c, ErrorLog__c
            FROM Callout__c
            WHERE JobId__c = :token
            LIMIT 1
        ];

        if (callouts.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'Missing Callout__c for GDPR Job ID: ' + token);
            return;
        }

        Callout__c currCallout = callouts[0];

        try {
            submitReserved(token, currCallout);
        } catch (Exception e) {
            currCallout.Status__c = 'Failed';
            currCallout.ErrorLog__c = e.getMessage() + '\n' + e.getStackTraceString();
        } finally {
            update currCallout;
        }
    }

    private void submitReserved(String token, Callout__c currCallout) {
        // Sandbox protection applies only to the new GDPR path.
        if (!Test.isRunningTest()) {
            Organization org = [SELECT IsSandbox FROM Organization LIMIT 1];
            GDPR_Cleanup_Setting__mdt settings =
                GDPR_Cleanup_Setting__mdt.getInstance('LeadCleanup');
            if (org.IsSandbox || settings == null ||
                settings.Enabled__c != true || settings.DryRun__c != false) {
                currCallout.Status__c = 'Failed';
                currCallout.ErrorLog__c = 'GDPR Contact Delete blocked by environment or settings.';
                return;
            }
        }

        List<GDPR_Deletion_Queue__c> queueRecords = [
            SELECT Id, LeadId__c FROM GDPR_Deletion_Queue__c
            WHERE MarketingCloudStatus__c = 'Submitting'
            AND MarketingCloudSubmissionToken__c = :token
            AND DeleteFromMarketingCloud__c = true AND LeadId__c != null
        ];
        if (queueRecords.isEmpty()) {

            currCallout.Status__c = 'OK';

            System.debug(
                LoggingLevel.INFO,
                'No pending GDPR contacts to delete.'
            );

            return;
        }

        List<String> mcKeysToDelete =
            new List<String>();

        Set<String> uniqueKeys =
            new Set<String>();

        for (GDPR_Deletion_Queue__c record : queueRecords) {

            String leadId = record.LeadId__c;

            if (
                String.isNotBlank(leadId) &&
                !uniqueKeys.contains(leadId)
            ) {

                // First version:
                // Salesforce Lead.Id = Marketing Cloud Contact Key
                mcKeysToDelete.add(leadId);

                uniqueKeys.add(leadId);
            }
        }

        if (mcKeysToDelete.isEmpty()) {

            currCallout.Status__c = 'OK';
            return;
        }

        DeleteByKeyRequest reqData =
            new DeleteByKeyRequest();

        reqData.values = mcKeysToDelete;
        reqData.DeleteOperationType =
            'ContactAndAttributes';

        Boolean success = false;
        String operationId;
        try {
            success = sendDeleteRequest(reqData, currCallout);
            if (success) {
                operationId = getAcceptedOperationId(currCallout.Response__c);
                success = operationId != null;
            }
        } catch (Exception e) {
            success = false;
            currCallout.ErrorLog__c = e.getMessage();
        }

        if (!success) {
            currCallout.Status__c = 'Failed';
            if (String.isBlank(currCallout.ErrorLog__c)) {
                currCallout.ErrorLog__c =
                    'Contact Delete was not confirmed with a valid operationID.';
            }
        }
        Datetime submittedAt = System.now();

        List<GDPR_Deletion_Queue__c> updates =
            new List<GDPR_Deletion_Queue__c>();

        for (GDPR_Deletion_Queue__c record : queueRecords) {

            if (!uniqueKeys.contains(record.LeadId__c)) {
                continue;
            }

            GDPR_Deletion_Queue__c updateRecord =
                new GDPR_Deletion_Queue__c(
                    Id = record.Id
                );

            if (success) {

                // MC Contact Delete is asynchronous.
                // Submitted does not mean deletion is completed.
                updateRecord.MarketingCloudStatus__c =
                    'Submitted';
                updateRecord.MarketingCloudOperationId__c = operationId;
                updateRecord.MarketingCloudSubmittedDate__c = submittedAt;
                updateRecord.ErrorMessage__c = null;

            } else {

                updateRecord.MarketingCloudStatus__c =
                    'Failed';

                updateRecord.ErrorMessage__c =
                    'Marketing Cloud delete request not confirmed. Review before retry. ' +
                    'See Callout__c: ' +
                    currCallout.Id;
            }

            updates.add(updateRecord);
        }

        if (!updates.isEmpty()) {
            update updates;
        }
        // Continue only after a confirmed submission. A later scheduled run
        // can process remaining Pending rows after an ambiguous response.
        if (success && !Test.isRunningTest()) {
            List<GDPR_Deletion_Queue__c> remaining = [
                SELECT Id FROM GDPR_Deletion_Queue__c
                WHERE DeleteFromMarketingCloud__c = true
                AND MarketingCloudStatus__c = 'Pending' AND LeadId__c != null LIMIT 1
            ];
            if (!remaining.isEmpty()) {
                ScheduleDeleteMcContacts.initDeleteGdprContacts();
            }
        }

        System.debug(
            LoggingLevel.INFO,
            'GDPR Marketing Cloud deletion submitted. ' +
            'Contacts: ' + mcKeysToDelete.size() +
            ', Success: ' + success
        );
    }

    // A successful HTTP response alone does not confirm submission.
    private static String getAcceptedOperationId(String responseBody) {
        Map<String, Object> payload = (Map<String, Object>)
            JSON.deserializeUntyped(responseBody);
        if (payload == null || !(payload.get('operationInitiated') instanceof Boolean) ||
            (Boolean)payload.get('operationInitiated') != true ||
            payload.get('operationID') == null) {
            return null;
        }
        String operationId = String.valueOf(payload.get('operationID'));
        if (String.isBlank(operationId) || operationId.length() > 50 ||
            !Pattern.matches('^[1-9][0-9]*$', operationId) ||
            Pattern.matches('0+', operationId)) {
            return null;
        }
        return operationId;
    }

    // ============================================================
    // SHARED MARKETING CLOUD API
    // ============================================================

    private Boolean sendDeleteRequest(
        DeleteByKeyRequest reqData,
        Callout__c currCallout
    ) {

        Http http = new Http();
        HttpRequest req = new HttpRequest();

        req.setMethod('POST');

        req.setEndpoint(
            BASE_URL + ENDPOINT
        );

        req.setHeader(
            GlobalConstants.HTTP_HEADER_FIELD_NAME_CONTENT_TYPE,
            GlobalConstants.HTTP_HEADER_FIELD_CONTENT_TYPE_VALUE_APPLICATION_JSON
        );

        String bodyAsString =
            reqData.toJson();

        req.setBodyAsBlob(
            Blob.valueOf(bodyAsString)
        );

        req.setTimeout(120000);

        currCallout.Request__c =
            bodyAsString;

        currCallout.Path__c =
            req.getEndpoint();

        HttpResponse res =
            http.send(req);

        currCallout.Response__c =
            res.getBody();

        currCallout.Code__c =
            String.valueOf(res.getStatusCode());

        Integer statusCode =
            res.getStatusCode();

        if (
            statusCode == 200 ||
            statusCode == 201 ||
            statusCode == 202
        ) {

            currCallout.Status__c = 'OK';

            System.debug(
                LoggingLevel.INFO,
                'Marketing Cloud delete request accepted: ' +
                res.getBody()
            );

        } else {

            currCallout.Status__c = 'Failed';

            System.debug(
                LoggingLevel.ERROR,
                'Marketing Cloud delete request failed: ' +
                res.getBody()
            );
        }

        return currCallout.Status__c == 'OK';
    }

    private class DeleteByKeyRequest {

        public List<String> values;
        public String DeleteOperationType;

        public String toJson() {
            return JSON.serialize(this);
        }
    }
}
