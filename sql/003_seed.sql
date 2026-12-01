-- Representative, rerunnable seed data. IDs 1-2 admins, 3-5 professors, 6-15 students.
TRUNCATE TABLE grades, enrollments, courses, users, audit_log RESTART IDENTITY CASCADE;
INSERT INTO users (user_id, db_username, full_name, email, phone, role) VALUES
 (1, 'admin1', 'Alex Admin', 'alex.admin@uni.lu', '+352 1', 'admin'),
 (2, 'admin2', 'Morgan Admin', 'morgan.admin@uni.lu', '+352 2', 'admin'),
 (3, 'prof1', 'Patricia Professor', 'patricia.prof@uni.lu', '+352 3', 'professor'),
 (4, 'prof2', 'Peter Professor', 'peter.prof@uni.lu', '+352 4', 'professor'),
 (5, 'prof3', 'Paul Professor', 'paul.prof@uni.lu', '+352 5', 'professor'),
 (6, 'student1', 'Sophie Student', 'sophie.student@uni.lu', '+352 6', 'student'),
 (7, 'student2', 'Sam Student', 'sam.student@uni.lu', '+352 7', 'student'),
 (8, 'student3', 'Sara Student', 'sara.student@uni.lu', '+352 8', 'student'),
 (9, 'student4', 'Sean Student', 'sean.student@uni.lu', '+352 9', 'student'),
 (10, 'student5', 'Salma Student', 'salma.student@uni.lu', '+352 10', 'student'),
 (11, 'student6', 'Steve Student', 'steve.student@uni.lu', '+352 11', 'student'),
 (12, 'student7', 'Sana Student', 'sana.student@uni.lu', '+352 12', 'student'),
 (13, 'student8', 'Simon Student', 'simon.student@uni.lu', '+352 13', 'student'),
 (14, 'student9', 'Susan Student', 'susan.student@uni.lu', '+352 14', 'student'),
 (15, 'student10', 'Stella Student', 'stella.student@uni.lu', '+352 15', 'student'),
 (16, 'auditor1', 'Alice Auditor', 'alice.auditor@uni.lu', '+352 16', 'auditor');

INSERT INTO courses (course_id, course_code, title, professor_id) VALUES
 (101, 'DBS101', 'Database Security', 3),
 (102, 'NET202', 'Computer Networks', 3),
 (103, 'ALG301', 'Algorithms', 4),
 (104, 'WEB201', 'Web Development', 4),
 (105, 'AI401', 'Artificial Intelligence', 5);

INSERT INTO enrollments (student_id, course_id, status) VALUES
 (6,101,'active'), (7,101,'active'), (8,101,'active'), (9,101,'active'),
 (10,102,'active'), (11,102,'active'), (12,102,'active'),
 (6,103,'completed'), (13,103,'active'), (14,104,'active'),
 (15,104,'active'), (6,105,'active'), (7,105,'active');

INSERT INTO grades (student_id, course_id, grade_value, graded_by) VALUES
 (6,101,16.50,3), (7,101,14.00,3), (8,101,18.25,3),
 (10,102,12.50,3), (11,102,15.75,3),
 (6,103,17.00,4), (13,103,13.50,4),
 (14,104,16.00,4), (15,104,11.25,4),
 (6,105,19.00,5);
