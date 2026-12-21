/**
 * @description       : Tests scheduling and initialization of
 *                      Marketing Cloud GDPR deletion verification.
 * @last modified on  : 2026-11-27
 */
@IsTest
private class ScheduleVerifyMcDeletionTest {

    @IsTest
    static void testScheduleIt() {

        Test.startTest();

        String jobId =
            ScheduleVerifyMcDeletion.scheduleIt();

        CronTrigger scheduledJob = [
            SELECT Id,
                   CronExpression,
                   TimesTriggered,
                   NextFireTime,
                   CronJobDetail.Name
            FROM CronTrigger
            WHERE Id = :jobId
        ];

        System.assertNotEquals(
            null,
            jobId
        );

        System.assertEquals(
            '0 0 * * * ?',
            scheduledJob.CronExpression
        );

        System.assertEquals(
            'MC Contacts - Verify GDPR Deletion',
            scheduledJob.CronJobDetail.Name
        );

        System.assertEquals(
            0,
            scheduledJob.TimesTriggered
        );

        System.assertNotEquals(
            null,
            scheduledJob.NextFireTime
        );

        Test.stopTest();
    }

    @IsTest
    static void testInitVerification() {

        Test.startTest();

        Id jobId =
            ScheduleVerifyMcDeletion.initVerification();

        Test.stopTest();

        AsyncApexJob job = [
            SELECT Id,
                   Status,
                   NumberOfErrors,
                   ApexClass.Name
            FROM AsyncApexJob
            WHERE Id = :jobId
        ];

        System.assertEquals(
            'McVerifyContactDeletionAsync',
            job.ApexClass.Name
        );

        System.assertEquals(
            'Completed',
            job.Status
        );

        System.assertEquals(
            0,
            job.NumberOfErrors
        );
    }

    @IsTest
    static void testExecute() {

        Test.startTest();

        new ScheduleVerifyMcDeletion().execute(null);

        Test.stopTest();

        List<AsyncApexJob> jobs = [
            SELECT Id,
                   Status,
                   NumberOfErrors
            FROM AsyncApexJob
            WHERE ApexClass.Name =
                'McVerifyContactDeletionAsync'
            AND JobType = 'Queueable'
        ];

        System.assertEquals(
            1,
            jobs.size()
        );

        System.assertEquals(
            'Completed',
            jobs[0].Status
        );

        System.assertEquals(
            0,
            jobs[0].NumberOfErrors
        );
    }
}