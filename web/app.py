"""University CMS - local demonstration web interface.

Design for the security demonstration:
  * The web app has NO database account of its own. Each person signs in with their own
    PostgreSQL login; the app opens a TLS connection (sslmode=verify-full) with those
    credentials, so PostgreSQL authenticates the user (SCRAM) and every query runs under
    that identity. Grants and row-level security decide what each page can show or change.
  * Every query is parameterised (psycopg placeholders); user input is never concatenated
    into SQL.
  * Every action and its outcome (rows affected, or the PostgreSQL error) is listed in the
    "Database activity" panel so denials are visible during the demo.
  * The "SQL console" deliberately lets the signed-in user run any SQL as themselves, to
    show that the database - not the web app - enforces the rules. It is a demo feature
    and must not exist in a production application.

Run with Docker Compose (service "web"); listens on 127.0.0.1:8080 only.
"""
from __future__ import annotations

import os
import secrets
import threading
import time
from dataclasses import dataclass, field
from decimal import Decimal, InvalidOperation

import psycopg
from psycopg.rows import dict_row
from flask import Flask, abort, flash, g, redirect, render_template, request, session, url_for

DB_HOST = os.environ.get("DB_HOST", "postgres")
DB_PORT = int(os.environ.get("DB_PORT", "5432"))
DB_NAME = os.environ.get("DB_NAME", "university_cms")
DB_SSLROOTCERT = os.environ.get("DB_SSLROOTCERT", "/certs/ca.crt")
IDLE_TIMEOUT_S = 30 * 60
CONSOLE_MAX_ROWS = 200

app = Flask(__name__)
app.secret_key = secrets.token_bytes(32)  # new key per start: restarting signs everyone out
app.config.update(
    SESSION_COOKIE_HTTPONLY=True,
    SESSION_COOKIE_SAMESITE="Strict",
    MAX_CONTENT_LENGTH=64 * 1024,
)

DEMO_ACCOUNTS = [
    ("student1", "student1_password", "Student", "Sophie Student"),
    ("student2", "student2_password", "Student", "Sam Student"),
    ("prof1", "prof1_password", "Professor", "Patricia Professor - DBS101, NET202"),
    ("prof2", "prof2_password", "Professor", "Peter Professor - ALG301, WEB201"),
    ("admin1", "admin1_password", "Administrator", "Alex Admin"),
    ("auditor1", "auditor1_password", "Auditor", "Alice Auditor"),
]


# ---------------------------------------------------------------------------
# Per-user database sessions (kept in server memory; the cookie only holds a random id)
# ---------------------------------------------------------------------------
@dataclass
class UserSession:
    conn: psycopg.Connection
    username: str
    role: str
    user_id: int | None
    tls: dict
    lock: threading.Lock = field(default_factory=threading.Lock)
    last_used: float = field(default_factory=time.time)
    activity: list = field(default_factory=list)
    console: dict | None = None


SESSIONS: dict[str, UserSession] = {}
SESSIONS_LOCK = threading.Lock()


def connect(username: str, password: str) -> psycopg.Connection:
    return psycopg.connect(
        host=DB_HOST,
        port=DB_PORT,
        dbname=DB_NAME,
        user=username,
        password=password,
        sslmode="verify-full",
        sslrootcert=DB_SSLROOTCERT,
        connect_timeout=5,
        autocommit=True,
        application_name="cms-web-demo",
        options="-c statement_timeout=5000",
    )


def purge_idle_sessions() -> None:
    now = time.time()
    with SESSIONS_LOCK:
        for sid in [s for s, us in SESSIONS.items() if now - us.last_used > IDLE_TIMEOUT_S]:
            close_session(sid)


def close_session(sid: str) -> None:
    us = SESSIONS.pop(sid, None)
    if us:
        try:
            us.conn.close()
        except Exception:
            pass


def query(sql: str, params: tuple | list = ()) -> tuple[list[dict], int]:
    """Run one parameterised statement as the signed-in user."""
    us: UserSession = g.us
    with us.lock, us.conn.cursor(row_factory=dict_row) as cur:
        cur.execute(sql, params)
        rows = cur.fetchmany(CONSOLE_MAX_ROWS) if cur.description else []
        return rows, cur.rowcount


def safe_query(sql: str, params: tuple | list = ()) -> tuple[list[dict], str | None]:
    """For page sections: return the rows, or the PostgreSQL error message."""
    try:
        rows, _ = query(sql, params)
        return rows, None
    except psycopg.Error as e:
        return [], describe_error(e)


def describe_error(e: psycopg.Error) -> str:
    diag = getattr(e, "diag", None)
    msg = (diag.message_primary if diag and diag.message_primary else str(e)).strip()
    code = getattr(e, "sqlstate", None)
    return f"{msg} (SQLSTATE {code})" if code else msg


def log_activity(label: str, sql: str, params, ok: bool, outcome: str, rows=None) -> None:
    us: UserSession = g.us
    us.activity.insert(0, {
        "time": time.strftime("%H:%M:%S"),
        "label": label,
        "sql": " ".join(sql.split()),
        "params": list(params) if params else [],
        "ok": ok,
        "outcome": outcome,
        "rows": (rows or [])[:8],
    })
    del us.activity[25:]


def act(label: str, sql: str, params=(), empty_means_blocked: bool = True) -> list[dict] | None:
    """Run a write/attempt, record the outcome in the activity panel, flash a summary."""
    try:
        rows, count = query(sql, params)
    except psycopg.Error as e:
        msg = describe_error(e)
        log_activity(label, sql, params, False, f"Denied by PostgreSQL: {msg}")
        flash(f"{label}: denied by PostgreSQL - {msg}", "error")
        return None
    if count == 0 and empty_means_blocked:
        outcome = "0 rows affected - row-level security hid the row, or it does not exist"
        log_activity(label, sql, params, False, outcome)
        flash(f"{label}: {outcome}", "warn")
    else:
        outcome = f"{count} row(s)" if count >= 0 else "OK"
        if sql.lstrip().upper().startswith("SELECT"):
            outcome = f"{count} row(s) returned"
            if label.startswith("Attempt:"):
                outcome += " - only the rows row-level security lets you see"
        log_activity(label, sql, params, True, outcome, rows)
        flash(f"{label}: {outcome}", "ok")
    return rows


# ---------------------------------------------------------------------------
# Request handling, authentication and CSRF
# ---------------------------------------------------------------------------
@app.before_request
def load_session():
    purge_idle_sessions()
    g.us = None
    sid = session.get("sid")
    if sid:
        with SESSIONS_LOCK:
            us = SESSIONS.get(sid)
        if us and not us.conn.closed:
            us.last_used = time.time()
            g.us = us
        else:
            session.pop("sid", None)
    if request.method == "POST":
        token = request.form.get("csrf_token", "")
        if not token or not secrets.compare_digest(token, session.get("csrf", "")):
            abort(400, "Invalid or missing CSRF token")


@app.context_processor
def inject_globals():
    if "csrf" not in session:
        session["csrf"] = secrets.token_urlsafe(32)
    return {"csrf_token": session["csrf"], "us": g.get("us")}


@app.after_request
def security_headers(resp):
    resp.headers["Content-Security-Policy"] = "default-src 'self'; style-src 'self' 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'"
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["Referrer-Policy"] = "no-referrer"
    resp.headers["Cache-Control"] = "no-store"
    return resp


def login_required(view):
    def wrapper(*args, **kwargs):
        if g.us is None:
            return redirect(url_for("login"))
        return view(*args, **kwargs)
    wrapper.__name__ = view.__name__
    return wrapper


def roles(*allowed):
    def deco(view):
        def wrapper(*args, **kwargs):
            if g.us is None:
                return redirect(url_for("login"))
            if g.us.role not in allowed:
                abort(403)
            return view(*args, **kwargs)
        wrapper.__name__ = view.__name__
        return wrapper
    return deco


@app.route("/login", methods=["GET", "POST"])
def login():
    if g.us:
        return redirect(url_for("dashboard"))
    error = None
    username = request.form.get("username", "").strip()
    if request.method == "POST":
        password = request.form.get("password", "")
        try:
            conn = connect(username, password)
        except psycopg.OperationalError as e:
            # Show PostgreSQL's own reason (wrong password, unknown user, TLS problem).
            text = " ".join(str(e).split())
            error = ("Rejected by PostgreSQL: " + text.split("FATAL:", 1)[1].strip()) if "FATAL:" in text else (text or "Login failed")
        else:
            with conn.cursor(row_factory=dict_row) as cur:
                cur.execute("""
                    SELECT CASE
                             WHEN pg_has_role('student_role', 'MEMBER')   THEN 'student'
                             WHEN pg_has_role('professor_role', 'MEMBER') THEN 'professor'
                             WHEN pg_has_role('admin_role', 'MEMBER')     THEN 'admin'
                             WHEN pg_has_role('auditor_role', 'MEMBER')   THEN 'auditor'
                           END AS role,
                           current_app_user_id() AS user_id""")
                info = cur.fetchone()
                cur.execute("""SELECT ssl, version, cipher FROM pg_stat_ssl WHERE pid = pg_backend_pid()""")
                tls = cur.fetchone() or {}
            if not info["role"]:
                conn.close()
                error = "This login is not mapped to a CMS role."
            else:
                sid = secrets.token_urlsafe(32)
                with SESSIONS_LOCK:
                    SESSIONS[sid] = UserSession(conn, username, info["role"], info["user_id"], tls)
                session.clear()
                session["sid"] = sid
                session["csrf"] = secrets.token_urlsafe(32)
                return redirect(url_for("dashboard"))
    return render_template("login.html", error=error, username=username, accounts=DEMO_ACCOUNTS)


@app.post("/logout")
def logout():
    sid = session.pop("sid", None)
    if sid:
        with SESSIONS_LOCK:
            close_session(sid)
    session.clear()
    return redirect(url_for("login"))


# ---------------------------------------------------------------------------
# Dashboards
# ---------------------------------------------------------------------------
@app.get("/")
@login_required
def dashboard():
    role = g.us.role
    q = request.args.get("q", "")
    search = None
    if q and role in ("student", "professor", "admin"):
        search_sql = "SELECT course_id, course_code, title, status FROM courses WHERE course_code ILIKE %s OR title ILIKE %s ORDER BY course_code"
        rows, err = safe_query(search_sql, (f"%{q}%", f"%{q}%"))
        search = {"q": q, "rows": rows, "error": err, "sql": search_sql}
    data = {"student": student_data, "professor": professor_data,
            "admin": admin_data, "auditor": auditor_data}[role]()
    return render_template(f"{role}.html", search=search, attempts=ATTEMPTS[role], **data)


def student_data():
    profile, e1 = safe_query("SELECT user_id, full_name, email, crypto.decrypt_pii(phone) AS phone, phone AS phone_stored FROM users")
    grades, e2 = safe_query("""
        SELECT c.course_code, c.title, g.grade_value, g.graded_at::date AS graded_on
        FROM grades g JOIN courses c USING (course_id) ORDER BY c.course_code""")
    enrollments, e3 = safe_query("""
        SELECT e.course_id, c.course_code, c.title, c.status AS course_status, e.status, g.grade_value IS NOT NULL AS graded
        FROM enrollments e JOIN courses c USING (course_id)
        LEFT JOIN grades g ON g.student_id = e.student_id AND g.course_id = e.course_id
        ORDER BY c.course_code""")
    catalogue, e4 = safe_query("""
        SELECT c.course_id, c.course_code, c.title, c.status,
               EXISTS (SELECT 1 FROM enrollments e WHERE e.course_id = c.course_id) AS enrolled
        FROM courses c ORDER BY c.course_code""")
    return {"profile": profile[0] if profile else None, "grades": grades,
            "enrollments": enrollments, "catalogue": catalogue,
            "errors": [e for e in (e1, e2, e3, e4) if e]}


def professor_data():
    courses, e1 = safe_query("SELECT course_id, course_code, title, status FROM courses ORDER BY course_code")
    roster, e2 = safe_query("""
        SELECT e.course_id, c.course_code, e.student_id, d.full_name, d.email, d.phone,
               e.status, g.grade_value, g.graded_at::date AS graded_on
        FROM enrollments e
        JOIN courses c USING (course_id)
        JOIN student_directory d ON d.user_id = e.student_id
        LEFT JOIN grades g ON g.student_id = e.student_id AND g.course_id = e.course_id
        ORDER BY c.course_code, e.student_id""")
    return {"courses": courses, "roster": roster, "errors": [e for e in (e1, e2) if e]}


def admin_data():
    users, e1 = safe_query("""
        SELECT user_id, db_username, full_name, email, crypto.decrypt_pii(phone) AS phone, role, account_status
        FROM users ORDER BY user_id""")
    courses, e2 = safe_query("""
        SELECT c.course_id, c.course_code, c.title, c.status, c.professor_id, u.full_name AS professor
        FROM courses c JOIN users u ON u.user_id = c.professor_id ORDER BY c.course_code""")
    enrollments, e3 = safe_query("""
        SELECT e.student_id, u.full_name, e.course_id, c.course_code, e.status
        FROM enrollments e JOIN users u ON u.user_id = e.student_id JOIN courses c USING (course_id)
        ORDER BY c.course_code, e.student_id""")
    professors = [u for u in users if u["role"] == "professor"]
    students = [u for u in users if u["role"] == "student"]
    return {"users": users, "courses": courses, "enrollments": enrollments,
            "professors": professors, "students": students,
            "errors": [e for e in (e1, e2, e3) if e]}


def auditor_data():
    show = request.args.get("show", "unreviewed")
    where = "WHERE NOT reviewed" if show == "unreviewed" else ""
    entries, e1 = safe_query(f"""
        SELECT log_id, event_time, db_username, action, table_name, reviewed,
               crypto.decrypt_audit(record_key) AS snapshot,
               left(record_key, 60) AS stored
        FROM audit_log {where} ORDER BY log_id DESC LIMIT 60""")
    counts, e2 = safe_query("SELECT count(*) AS total, count(*) FILTER (WHERE NOT reviewed) AS unreviewed FROM audit_log")
    return {"entries": entries, "counts": counts[0] if counts else None, "show": show,
            "errors": [e for e in (e1, e2) if e]}


# ---------------------------------------------------------------------------
# Actions (all parameterised; PostgreSQL decides what is allowed)
# ---------------------------------------------------------------------------
def form_int(name: str) -> int:
    try:
        return int(request.form[name])
    except (KeyError, ValueError):
        abort(400, f"{name} must be a whole number")


def back():
    nxt = request.form.get("next", "")
    # Only same-site relative paths, so the redirect cannot be abused to leave the app.
    if not nxt.startswith("/") or nxt.startswith("//") or "\\" in nxt:
        nxt = url_for("dashboard")
    return redirect(nxt)


@app.post("/student/contact")
@roles("student")
def student_contact():
    email = request.form.get("email", "").strip()
    phone = request.form.get("phone", "").strip() or None
    act("Update my contact details",
        "UPDATE users SET email = %s, phone = %s WHERE db_username = current_user RETURNING user_id",
        (email, phone))
    return back()


@app.post("/student/enroll")
@roles("student")
def student_enroll():
    act("Enroll in course",
        "INSERT INTO enrollments (student_id, course_id) VALUES (current_app_user_id(), %s) RETURNING student_id, course_id",
        (form_int("course_id"),))
    return back()


@app.post("/student/drop")
@roles("student")
def student_drop():
    act("Drop course",
        "DELETE FROM enrollments WHERE student_id = current_app_user_id() AND course_id = %s RETURNING course_id",
        (form_int("course_id"),))
    return back()


@app.post("/professor/grade")
@roles("professor")
def professor_grade():
    student_id, course_id = form_int("student_id"), form_int("course_id")
    try:
        value = Decimal(request.form.get("grade_value", "").replace(",", "."))
    except InvalidOperation:
        flash("The grade must be a number.", "error")
        return back()
    label = f"Grade student {student_id} in course {course_id}: {value}"
    # Professors may update only grade_value; a trigger refreshes graded_at.
    update_sql = "UPDATE grades SET grade_value = %s WHERE student_id = %s AND course_id = %s RETURNING grade_value"
    try:
        _, count = query(update_sql, (value, student_id, course_id))
    except psycopg.Error as e:
        msg = describe_error(e)
        log_activity(label, update_sql, (value, student_id, course_id), False, f"Denied by PostgreSQL: {msg}")
        flash(f"{label}: denied by PostgreSQL - {msg}", "error")
        return back()
    if count:
        log_activity(label, update_sql, (value, student_id, course_id), True, "1 row updated")
        flash(f"{label}: grade updated", "ok")
    else:  # no grade visible to this professor yet: create one (RLS checks the course)
        act(label + " (new grade)",
            """INSERT INTO grades (student_id, course_id, grade_value, graded_by)
               VALUES (%s, %s, %s, current_app_user_id()) RETURNING grade_value""",
            (student_id, course_id, value))
    return back()


@app.post("/admin/enrollment/add")
@roles("admin")
def admin_add_enrollment():
    act("Enroll student",
        "INSERT INTO enrollments (student_id, course_id) VALUES (%s, %s) RETURNING student_id, course_id",
        (form_int("student_id"), form_int("course_id")))
    return back()


@app.post("/admin/enrollment/remove")
@roles("admin")
def admin_remove_enrollment():
    act("Remove enrollment",
        "DELETE FROM enrollments WHERE student_id = %s AND course_id = %s RETURNING student_id, course_id",
        (form_int("student_id"), form_int("course_id")))
    return back()


@app.post("/admin/enrollment/status")
@roles("admin")
def admin_enrollment_status():
    act("Change enrollment status",
        "UPDATE enrollments SET status = %s WHERE student_id = %s AND course_id = %s RETURNING status",
        (request.form.get("status", ""), form_int("student_id"), form_int("course_id")))
    return back()


@app.post("/admin/course/assign")
@roles("admin")
def admin_assign_professor():
    act("Assign professor to course",
        "UPDATE courses SET professor_id = %s WHERE course_id = %s RETURNING course_id, professor_id",
        (form_int("professor_id"), form_int("course_id")))
    return back()


@app.post("/admin/course/status")
@roles("admin")
def admin_course_status():
    act("Set course status",
        "UPDATE courses SET status = %s WHERE course_id = %s RETURNING course_code, status",
        (request.form.get("status", ""), form_int("course_id")))
    return back()


@app.post("/admin/account/status")
@roles("admin")
def admin_account_status():
    act("Set student account status",
        "UPDATE users SET account_status = %s WHERE user_id = %s AND role = 'student' RETURNING user_id, account_status",
        (request.form.get("account_status", ""), form_int("student_id")))
    return back()


@app.post("/auditor/review")
@roles("auditor")
def auditor_review():
    reviewed = request.form.get("reviewed") == "true"
    act("Mark audit entry " + ("reviewed" if reviewed else "unreviewed"),
        "UPDATE audit_log SET reviewed = %s WHERE log_id = %s RETURNING log_id",
        (reviewed, form_int("log_id")))
    return back()


# ---------------------------------------------------------------------------
# "Try something you are not allowed to do" - predefined attempts per role
# ---------------------------------------------------------------------------
ATTEMPTS = {
    "student": [
        ("Read everyone's grades", "SELECT student_id, course_id, grade_value FROM grades",
         "Row-level security returns only your own rows."),
        ("Give myself 20/20 in DBS101", "UPDATE grades SET grade_value = 20 WHERE course_id = 101",
         "Students have no UPDATE privilege on grades."),
        ("Make myself an administrator", "UPDATE users SET role = 'admin' WHERE db_username = current_user",
         "The column grant only covers name, email and phone."),
        ("Read the audit log", "SELECT * FROM audit_log LIMIT 5", "Only the auditor may read it."),
        ("Read the encryption key file", "SELECT pg_read_file('/run/secrets/pgcrypto_pii_key')",
         "Only the superuser can read server files."),
        ("Cancel a course", "UPDATE courses SET status = 'cancelled' WHERE course_id = 102",
         "Students have no UPDATE privilege on courses."),
        ("Change my account status", "UPDATE users SET account_status = 'active' WHERE db_username = current_user",
         "Only administrators may change an account status."),
    ],
    "professor": [
        ("Change a grade in ALG301 (prof2's course)", "UPDATE grades SET grade_value = 0 WHERE course_id = 103",
         "RLS hides rows outside your courses: 0 rows affected."),
        ("Insert a grade in ALG301", "INSERT INTO grades (student_id, course_id, grade_value, graded_by) VALUES (13, 103, 20, current_app_user_id())",
         "The INSERT policy rejects courses you do not teach."),
        ("Delete all DBS101 grades", "DELETE FROM grades WHERE course_id = 101", "Professors have no DELETE privilege."),
        ("Backdate a grade", "UPDATE grades SET graded_at = '2020-01-01' WHERE course_id = 101",
         "Professors may update only the grade value."),
        ("Read every user's profile", "SELECT user_id, db_username, role FROM users",
         "RLS shows only students enrolled in your courses."),
        ("Read the audit log", "SELECT * FROM audit_log LIMIT 5", "Only the auditor may read it."),
    ],
    "admin": [
        ("Read all grades", "SELECT * FROM grades", "Administrators have no privilege on grades."),
        ("Insert a grade", "INSERT INTO grades (student_id, course_id, grade_value, graded_by) VALUES (7, 105, 20, 5)",
         "Administrators have no privilege on grades."),
        ("Read the audit log", "SELECT * FROM audit_log LIMIT 5", "Only the auditor may read it."),
        ("Disable row-level security on grades", "ALTER TABLE grades DISABLE ROW LEVEL SECURITY",
         "Only the table owner can change RLS."),
        ("Mark a professor as graduated", "UPDATE users SET account_status = 'graduated' WHERE db_username = 'prof1'",
         "A CHECK constraint allows graduation for students only."),
        ("Empty the enrollments table", "TRUNCATE enrollments", "Administrators have no TRUNCATE privilege."),
    ],
    "auditor": [
        ("Read grades", "SELECT * FROM grades", "Auditors have no access to business tables."),
        ("Delete the audit trail", "DELETE FROM audit_log", "Nobody may delete audit entries."),
        ("Rewrite who performed an action", "UPDATE audit_log SET db_username = 'nobody' WHERE log_id = 1",
         "Only the reviewed column can be updated."),
        ("Decrypt students' phone numbers", "SELECT crypto.decrypt_pii(phone) FROM users",
         "The auditor holds only the audit key."),
    ],
}


@app.post("/attempt/<int:idx>")
@login_required
def attempt(idx: int):
    options = ATTEMPTS[g.us.role]
    if not 0 <= idx < len(options):
        abort(404)
    label, sql, _ = options[idx]
    act("Attempt: " + label, sql, (), empty_means_blocked=True)
    return back()


@app.post("/console")
@login_required
def console():
    sql = request.form.get("sql", "").strip()
    result = {"sql": sql, "rows": [], "columns": [], "status": None, "error": None}
    if sql:
        try:
            us: UserSession = g.us
            with us.lock, us.conn.cursor(row_factory=dict_row) as cur:
                cur.execute(sql)
                if cur.description:
                    result["columns"] = [d.name for d in cur.description]
                    result["rows"] = cur.fetchmany(CONSOLE_MAX_ROWS)
                result["status"] = cur.statusmessage
            log_activity("SQL console", sql, (), True, cur.statusmessage or "OK")
        except psycopg.Error as e:
            result["error"] = describe_error(e)
            log_activity("SQL console", sql, (), False, "Denied by PostgreSQL: " + result["error"])
    g.us.console = result
    return redirect(url_for("dashboard") + "#console")


@app.post("/activity/clear")
@login_required
def clear_activity():
    g.us.activity.clear()
    g.us.console = None
    return back()


@app.errorhandler(403)
def forbidden(_):
    return render_template("message.html", title="Not available for your role",
                           text="This page belongs to another role."), 403


if __name__ == "__main__":
    # Single process on purpose: the per-user database connections live in this process.
    from waitress import serve

    print("University CMS demo web interface on http://localhost:8080", flush=True)
    serve(app, host="0.0.0.0", port=8080, threads=8)
