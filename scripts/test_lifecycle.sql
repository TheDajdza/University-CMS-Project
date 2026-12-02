-- Use the authenticated postgres session to exercise each role in a single transaction.
BEGIN;

\echo '== students cannot change course or account status =='
SET SESSION AUTHORIZATION student1;
DO $$
BEGIN
    BEGIN
        UPDATE courses SET status = 'cancelled' WHERE course_id = 102;
        RAISE EXCEPTION 'Student could change course status';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    BEGIN
        UPDATE users SET account_status = 'graduated' WHERE user_id = 6;
        RAISE EXCEPTION 'Student could change account status';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$$;
RESET SESSION AUTHORIZATION;

\echo '== an administrator can cancel a course and existing enrollments remain =='
SET SESSION AUTHORIZATION admin1;
DO $$
BEGIN
    UPDATE courses SET status = 'cancelled' WHERE course_id = 102;
    IF NOT FOUND OR NOT EXISTS (
        SELECT 1 FROM enrollments WHERE student_id = 10 AND course_id = 102
    ) THEN
        RAISE EXCEPTION 'Course cancellation failed or removed an existing enrollment';
    END IF;

    INSERT INTO enrollments (student_id, course_id) VALUES (7, 103);
    BEGIN
        INSERT INTO enrollments (student_id, course_id) VALUES (7, 102);
        RAISE EXCEPTION 'Administrator inserted an enrollment in a cancelled course';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
    BEGIN
        UPDATE enrollments SET course_id = 102 WHERE student_id = 7 AND course_id = 103;
        RAISE EXCEPTION 'Administrator moved an enrollment to a cancelled course';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    UPDATE enrollments SET status = 'completed' WHERE student_id = 10 AND course_id = 102;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Administrator could not update a historical enrollment';
    END IF;
END;
$$;
RESET SESSION AUTHORIZATION;

\echo '== students can see a cancelled course but cannot enroll in it =='
SET SESSION AUTHORIZATION student1;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM courses WHERE course_id = 102 AND status = 'cancelled') THEN
        RAISE EXCEPTION 'Student could not see the cancelled course status';
    END IF;
    BEGIN
        INSERT INTO enrollments (student_id, course_id) VALUES (6, 102);
        RAISE EXCEPTION 'Student enrolled in a cancelled course';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
END;
$$;
RESET SESSION AUTHORIZATION;

\echo '== an administrator can mark a student as graduated =='
SET SESSION AUTHORIZATION admin1;
DO $$
BEGIN
    UPDATE users SET account_status = 'graduated' WHERE user_id = 7;
    IF NOT FOUND OR NOT EXISTS (
        SELECT 1 FROM enrollments WHERE student_id = 7 AND course_id = 101
    ) THEN
        RAISE EXCEPTION 'Graduation failed or removed an existing enrollment';
    END IF;
END;
$$;
RESET SESSION AUTHORIZATION;

\echo '== graduation blocks all student reads and writes =='
SET SESSION AUTHORIZATION student2;
DO $$
BEGIN
    IF EXISTS (SELECT user_id FROM users) OR EXISTS (SELECT 1 FROM courses)
       OR EXISTS (SELECT 1 FROM enrollments) OR EXISTS (SELECT 1 FROM grades) THEN
        RAISE EXCEPTION 'Graduated student could still read CMS data';
    END IF;

    UPDATE users SET phone = 'test' WHERE user_id = 7;
    IF FOUND THEN
        RAISE EXCEPTION 'Graduated student updated their profile';
    END IF;
    DELETE FROM enrollments WHERE student_id = 7 AND course_id = 103;
    IF FOUND THEN
        RAISE EXCEPTION 'Graduated student deleted an ungraded enrollment';
    END IF;
    BEGIN
        INSERT INTO enrollments (student_id, course_id) VALUES (7, 104);
        RAISE EXCEPTION 'Graduated student enrolled in an open course';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$$;
RESET SESSION AUTHORIZATION;

\echo '== an assigned professor retains access to both sets of academic records =='
SET SESSION AUTHORIZATION prof1;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM grades WHERE student_id = 10 AND course_id = 102 AND grade_value = 12.50)
       OR NOT EXISTS (SELECT 1 FROM grades WHERE student_id = 7 AND course_id = 101 AND grade_value = 14.00)
       OR NOT EXISTS (SELECT 1 FROM enrollments WHERE student_id = 7 AND course_id = 101) THEN
        RAISE EXCEPTION 'The assigned professor lost access to academic records';
    END IF;
END;
$$;
RESET SESSION AUTHORIZATION;

ROLLBACK;
\echo '== course cancellation and graduation tests passed =='
