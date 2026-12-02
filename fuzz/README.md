# Fuzzing

Grammar-based fuzzing of the web interface and the database with
[Fandango](https://fandango-fuzzer.github.io/). Fandango generates hostile
inputs from the two grammars in this folder; [`fuzz.py`](fuzz.py) sends them to
the website and database and checks 10 security rules.

| File | Purpose |
|---|---|
| `payloads.fan` | Hostile web-form values: SQL injection (tautologies, UNION, stacked queries, blind), XSS, and PGP-armour strings aimed at the column-encryption code |
| `sql.fan` | Complete SQL statements (SELECT, UPDATE, DELETE, admin commands) run under real application logins — the database, not the website, must refuse what a login may not do |
| `fuzz.py` | Generates 56 inputs with a fixed seed (8 per attack family), plants canaries in place of other students' phones and grades so a leak is recognised wherever it appears, then checks 10 rules |
| `compose.yml` | Override used only by the test script: a disposable copy of the stack (project `cms-fuzz`, its own volume, port 18080), so the demo database and the backups folder are never touched |

## Running

```bash
python -m pip install fandango-fuzzer        # once; Python 3.10 or newer
bash scripts/test_fuzz.sh                    # 10 selected rules, about 2 minutes
```

`scripts/test_fuzz.sh` starts the disposable copy, runs `fuzz.py` against it and
removes the copy afterwards. On Windows use Git Bash (in PowerShell, `bash` may
open WSL): `& "C:\Program Files\Git\bin\bash.exe" scripts/test_fuzz.sh`. Set
`PYTHON=/path/to/python` to choose a specific Python. The exit code is 1 while a
rule fails.

## The 10 rules

1. No attack signs in (16 checks)
2. Hostile HTML is always escaped (80 checks)
3. A student never sees other students' data (80 checks)
4. No input can delay a page — blind injection (80 checks)
5. A wrong CSRF token is always refused (16 checks)
6. The redirect field never leaves the website (16 checks)
7. Search treats an attack as plain text (16 checks)
8. A student cannot change other people's data
9. Tables, policies and grants stay unchanged
10. A student's data never breaks staff pages

In the recorded run 9 rules held (322 checks in total) and 1 broke, and is
**not fixed**: a phone starting with `-----BEGIN PGP MESSAGE-----` is taken for
ciphertext by `crypto.is_encrypted` and stored unencrypted; `decrypt_pii` then
fails and the admin page shows an error until the phone is changed. Other known
bugs, outside the 10 rules and not fixed: unusual characters in the CSRF field
or a NUL character in the login give HTTP 500, a student can insert their own
enrollment as `dropped`, and e-mail addresses are not validated.

A rule that held is evidence, not proof. Full output:
[`evidence/logs/fuzz_tests.txt`](../evidence/logs/fuzz_tests.txt)
