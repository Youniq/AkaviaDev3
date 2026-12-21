/**
 * @description       : Schedules verification of asynchronous
 *                      Marketing Cloud GDPR contact deletions.
 * @last modified on  : 2026-11-27
 *
 * MANUAL EXECUTION (Execute Anonymous):
 * Id jobId = ScheduleVerifyMcDeletion.initVerification();
 * System.debug('Verification JobId: ' + jobId);
 *
 * SCHEDULE JOB (Execute Anonymous):
 * String jobId = ScheduleVerifyMcDeletion.scheduleIt();
 * System.debug('Scheduled JobId: ' + jobId);
 *
 * SCHEDULE:
 * Every hour, on the hour (0 0 * * * ?).
 *
 * IMPORTANT:
 * Actual Marketing Cloud API callouts are blocked in sandboxes.
 * Do not activate the schedule in PROD until the Marketing Cloud
 * deletion status codes have been verified and configured.
 */
public with sharing class ScheduleVerifyMcDeletion
    implements Schedulable {

    private static final String CRON_EXPR =
        '0 0 * * * ?';

    private static final String JOB_NAME =
        'MC Contacts - Verify GDPR Deletion';

    public static String scheduleIt() {

        return System.schedule(
            JOB_NAME,
            CRON_EXPR,
            new ScheduleVerifyMcDeletion()
        );
    }

    public void execute(SchedulableContext context) {

        initVerification();
    }

    public static Id initVerification() {

        return System.enqueueJob(
            new McVerifyContactDeletionAsync()
        );
    }
}