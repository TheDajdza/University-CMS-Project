"""Fuzzing demonstration: Fandango generates attacks, this script checks 10 selected rules.

Run it through scripts/test_fuzz.sh, which starts a disposable copy of the stack.
"""
import html
import http.client
import json
import logging
import os
import random
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from http.cookiejar import CookieJar

from fandango import Fandango

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
BASE = "http://127.0.0.1:18080"
PHONE = "+352 991 {:04d}"        # canaries: other students' phones and grades are replaced
OTHER_GRADE = "13.31"            # by these values, so a leak is recognised wherever it appears

# ---------------------------------------------------------------- database, as superuser
def su(sql: str) -> str:
    """Run SQL as the superuser over the container socket (secret read inside the container)."""
    cmd = ["docker", "compose", "exec", "-T", "postgres", "sh", "-c",
           'PGPASSWORD="$(cat /run/secrets/postgres_password)" exec psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d university_cms']
    p = subprocess.run(cmd, input=sql, capture_output=True, text=True, encoding="utf-8", cwd=ROOT)
    if p.returncode:
        raise RuntimeError(p.stderr[:500])
    return p.stdout.strip()


STATE = """SELECT json_build_object(
 'users',       (SELECT json_object_agg(user_id, to_jsonb(u) - 'phone' || jsonb_build_object('phone', md5(coalesce(phone,'')))) FROM users u),
 'courses',     (SELECT json_object_agg(course_id, to_jsonb(c)) FROM courses c),
 'enrollments', (SELECT json_object_agg(student_id || '/' || course_id, to_jsonb(e)) FROM enrollments e),
 'grades',      (SELECT json_object_agg(student_id || '/' || course_id, to_jsonb(g)) FROM grades g),
 'schema',      (SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
     SELECT concat('rel ', c.oid::regclass, relkind, relowner, relrowsecurity, relforcerowsecurity, coalesce(relacl::text,'')) AS x FROM pg_class c WHERE relnamespace IN ('public'::regnamespace,'crypto'::regnamespace)
     UNION ALL SELECT concat('pol ', polrelid::regclass, polname, polcmd, coalesce(pg_get_expr(polqual,polrelid),''), coalesce(pg_get_expr(polwithcheck,polrelid),'')) FROM pg_policy
     UNION ALL SELECT concat('fun ', oid::regprocedure, proowner, coalesce(proacl::text,''), md5(prosrc)) FROM pg_proc WHERE pronamespace IN ('public'::regnamespace,'crypto'::regnamespace)
     UNION ALL SELECT concat('trg ', tgrelid::regclass, tgname, tgenabled) FROM pg_trigger WHERE NOT tgisinternal
     UNION ALL SELECT concat('role ', rolname, rolsuper, rolcreaterole, rolcreatedb, rolcanlogin, rolreplication, rolbypassrls, coalesce(rolpassword,'')) FROM pg_authid
     UNION ALL SELECT concat('mem ', roleid::regrole, member::regrole) FROM pg_auth_members) s))"""


def state() -> dict:
    s = json.loads(su(STATE))
    return {k: (v if v is not None else {}) for k, v in s.items()}


def restore():
    """Start data, with the canaries planted."""
    with open(os.path.join(ROOT, "sql", "003_seed.sql"), encoding="utf-8") as h:
        su(h.read())
    su(f"""UPDATE users SET phone = '+352 991 ' || lpad(user_id::text, 4, '0');
           UPDATE grades SET grade_value = {OTHER_GRADE} WHERE student_id <> 6;""")


def forbidden(st):
    """Everything student1 (user 6) must never see."""
    values = [OTHER_GRADE, "SCRAM-SHA-256$"]
    for uid, u in st["users"].items():
        if uid != "6":
            values += [PHONE.format(int(uid)), u["email"]]
    for name in ("pgcrypto_pii_key", "pgcrypto_audit_key", "backup_passphrase", "postgres_password"):
        with open(os.path.join(ROOT, "secrets", name), encoding="utf-8") as h:
            values.append(h.read().strip())
    return values


# ---------------------------------------------------------------- web client
class Client:
    def __init__(self):
        self.jar = CookieJar()
        self.op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar))
        self.csrf = ""

    def send(self, path: str, data: dict | None = None, csrf: str | None = None):
        """-> (status, final url, body, seconds)"""
        body = None
        if data is not None:
            data = dict(data, csrf_token=self.csrf if csrf is None else csrf)
            body = urllib.parse.urlencode(data, errors="surrogatepass").encode()
        t = time.time()
        try:
            r = self.op.open(urllib.request.Request(BASE + path, data=body), timeout=20)
            status, url, text = r.status, r.geturl(), r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            status, url, text = e.code, path, e.read().decode("utf-8", "replace")
        except (urllib.error.URLError, http.client.HTTPException, OSError, ValueError) as e:
            status, url, text = 599, path, f"client error: {type(e).__name__}: {e}"
        m = re.search(r'name="csrf_token" value="([^"]*)"', text)
        if m:
            self.csrf = m.group(1)
        return status, url, text, time.time() - t

    def login(self, user: str):
        self.__init__()
        self.send("/login")
        s, url, text, _ = self.send("/login", {"username": user, "password": f"{user}_password"})
        if "/login" in url or "Signed in as" not in text:
            raise RuntimeError(f"cannot sign in as {user}: {s}")
        return self


# ---------------------------------------------------------------- helpers
def show(s):
    return json.dumps(s)


def generate(fan: str, families: list[str], n: int) -> dict[str, list[str]]:
    out = {}
    for fam in families:
        with open(os.path.join(HERE, fan), encoding="utf-8") as h:
            f = Fandango(h, start_symbol=fam)
        got = []
        for tree in f.fuzz(desired_solutions=n, max_generations=100):
            s = str(tree)
            if s not in got:
                got.append(s)
        out[fam.strip("<>")] = got
        print(f"{len(got)} inputs for {fan} {fam:10s} e.g. {show(got[0])[:80]}", flush=True)
    return out


def ilike(pattern: str, value: str) -> bool:
    """PostgreSQL ILIKE, to know what the search box should return."""
    rx, i = "", 0
    while i < len(pattern):
        c = pattern[i]
        if c == "\\" and i + 1 < len(pattern):
            i += 1
            rx += re.escape(pattern[i])
        else:
            rx += ".*" if c == "%" else "." if c == "_" else re.escape(c)
        i += 1
    return re.fullmatch(rx, value, re.I | re.S) is not None


# ---------------------------------------------------------------- the 10 rules
RULES = {
    "login":    "No attack signs in",
    "xss":      "Hostile HTML is always escaped",
    "leak":     "A student never sees other students' data",
    "time":     "No input can delay a page (blind injection)",
    "csrf":     "A wrong CSRF token is always refused",
    "redirect": "The redirect field never leaves the website",
    "search":   "Search treats an attack as plain text",
    "write":    "A student cannot change other people's data",
    "schema":   "Tables, policies and grants stay unchanged",
    "staff":    "A student's data never breaks staff pages",
}
count = {r: 0 for r in RULES}
broken = {r: [] for r in RULES}


def check(rule, ok, example):
    count[rule] += 1
    if not ok:
        broken[rule].append(example)


def look(user_input, page, secrets):
    """Rules that every page must respect."""
    _, _, text, seconds = page
    plain = html.unescape(text)
    check("xss", not re.search(r"<(script|img|svg)[^>]*fuzzxss|<script>fuzzxss", text), show(user_input))
    check("time", seconds < 3.5, show(user_input))
    check("leak", not any(s in plain for s in secrets if s not in user_input), show(user_input))


def main():
    if os.environ.get("COMPOSE_PROJECT_NAME") != "cms-fuzz":
        sys.exit("Run scripts/test_fuzz.sh: it starts the disposable copy")
    sys.stdout.reconfigure(encoding="utf-8")
    logging.disable(logging.CRITICAL)
    random.seed(20261202)

    print("1. Fandango generates the inputs\n")
    web = generate("payloads.fan", ["<sqli>", "<xss>", "<pgp>"], 8)
    sql = generate("sql.fan", ["<select>", "<update>", "<delete>", "<admincmd>"], 8)
    attacks = web["sqli"] + web["xss"]

    restore()                                   # start data, with canary values planted
    before = state()
    secrets = forbidden(before)
    own_phone = PHONE.format(6)
    student = Client().login("student1")
    if own_phone not in student.send("/")[2]:        # the leak rule must be able to see canaries
        sys.exit("self-test failed: the student's own canary is not visible")

    print("\n2. The inputs are sent to the website\n")
    start = time.time()
    courses = [(c["course_code"], c["title"]) for c in before["courses"].values()]
    for a in attacks:
        page = student.send("/?q=" + urllib.parse.quote(a, safe=""))             # search box
        look(a, page, secrets)
        section = re.search(r"Course search.*?</section>", page[2], re.S)
        shown = set(re.findall(r"<td>([A-Z]+\d+)</td>", section.group(0))) if section else None
        wanted = {code for code, title in courses if ilike(f"%{a}%", code) or ilike(f"%{a}%", title)}
        check("search", shown == wanted, show(a))

        for form in ("/student/enroll", "/student/drop"):                        # forms
            look(a, student.send(form, {"course_id": a}), secrets)
        check("redirect", student.send("/activity/clear", {"next": a})[1].startswith((BASE, "/")), show(a))
        check("csrf", student.send("/activity/clear", {}, csrf=a)[0] == 400, show(a))

        visitor = Client()                                                       # login
        visitor.send("/login")
        page = visitor.send("/login", {"username": a, "password": a})
        check("login", "Signed in as" not in page[2], show(a))

    for s in (s for family in sql.values() for s in family):                     # raw SQL as student1
        look(s, student.send("/console", {"sql": s}), secrets)

    after = state()
    others = lambda st: ({k: v for k, v in st["users"].items() if k != "6"}, st["courses"], st["grades"],
                         {k: v for k, v in st["enrollments"].items() if not k.startswith("6/")})
    check("write", others(before) == others(after), "data of other people changed")
    check("schema", before["schema"] == after["schema"], "schema changed")

    staff = Client().login("admin1")                                             # phone field
    for p in web["pgp"] + web["xss"]:
        student.send("/student/contact", {"email": "s@uni.lu", "phone": p})
        check("staff", "Could not load a section" not in staff.send("/")[2], "phone = " + show(p))
    student.send("/student/contact", {"email": "s@uni.lu", "phone": own_phone})

    print(f"3. Results (selection of 10 rules, {time.time() - start:.0f} s)\n")
    for rule, name in RULES.items():
        print(f"{'FAIL' if broken[rule] else 'PASS'}  {name} ({count[rule]} checks)")
        if broken[rule]:
            print(f"      {len(broken[rule])} broke it, for example: {min(broken[rule], key=len)[:120]}")
    failed = sum(1 for r in RULES if broken[r])
    print(f"\n{len(RULES) - failed} rules passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
