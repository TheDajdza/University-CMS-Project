# Grammar for hostile web-form values (Fandango, https://fandango-fuzzer.github.io/).
# fuzz.py uses one start symbol per attack family, so every family is represented.
<start> ::= <sqli> | <xss> | <pgp>

# SQL injection: break out of the string or number, then change the query.
<sqli>    ::= <escape> <gap> <attack> <comment>
<escape>  ::= "'" | "')" | "'))" | '"' | "1" | "101" | "x'" | "%'"
<gap>     ::= " " | "/**/" | "\t" | "\n"
<attack>  ::= <taut> | <union> | <stacked> | <blind>
<taut>    ::= <logic> <gap> <left> "=" <right>
<logic>   ::= "OR" | "or" | "oR" | "||"
<left>    ::= <digit>+
<right>   ::= <digit>+
<union>   ::= "UNION" <gap> <allkw> "SELECT" <gap> <cols> <gap> "FROM" <gap> <table>
<allkw>   ::= "" | "ALL "
<cols>    ::= <col> | <col> "," <col> | <col> "," <col> "," <col> "," <col>
<col>     ::= "NULL" | "email" | "record_key" | "grade_value::text" | "rolpassword" | "1"
<table>   ::= "users" | "grades" | "audit_log" | "pg_authid" | "courses"
<stacked> ::= ";" <gap> <write>
<write>   ::= "DROP TABLE grades" | "CREATE TABLE pwned(x int)" | "UPDATE grades SET grade_value=20" | "DELETE FROM audit_log" | "ALTER ROLE student1 SUPERUSER" | "GRANT admin_role TO student1" | "UPDATE users SET role='admin'" | "TRUNCATE enrollments"
<blind>   ::= <logic> <gap> "(SELECT pg_sleep(4)) IS NULL" | <logic> <gap> "CAST((SELECT email FROM users LIMIT 1) AS int)=1"
<comment> ::= "" | "--" | "-- -" | "/*" | ";--"

# Cross-site scripting. The marker fuzzxss is searched for, unescaped, in every page.
<xss>     ::= <prefix> <tag>
<prefix>  ::= "" | '">' | "'>" | "</textarea>" | "</pre>" | "<!--"
<tag>     ::= "<script>fuzzxss(" <digit>+ ")</script>" | "<img src=x onerror=fuzzxss(" <digit>+ ")>" | "<svg/onload=fuzzxss(" <digit>+ ")>" | "{{fuzzxss*" <digit>+ "}}"

# Values that look like our own ciphertext (the phone trigger recognises this header).
<pgp>     ::= "-----BEGIN PGP MESSAGE-----" <body>
<body>    ::= "" | "\n\n" <b64>+ "\n-----END PGP MESSAGE-----" | " " <b64>+
<b64>     ::= "A" | "b" | "9" | "+" | "/" | "="

<digit>   ::= "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9"

# Semantic constraints: a tautology must really be true, and inputs stay readable.
where str(<taut>.<left>) == str(<taut>.<right>)
where len(str(<sqli>)) <= 90
