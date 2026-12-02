# PostgreSQL 16 with the project's hardened client authentication rules and
# GnuPG for encrypting archived WAL segments.
FROM postgres:16-alpine

RUN apk add --no-cache gnupg

COPY pg_hba.conf /etc/postgresql/pg_hba.conf
COPY entrypoint-tls.sh archive_wal.sh restore_wal.sh /usr/local/bin/
RUN chmod 644 /etc/postgresql/pg_hba.conf \
 && chmod 755 /usr/local/bin/entrypoint-tls.sh /usr/local/bin/archive_wal.sh /usr/local/bin/restore_wal.sh

ENTRYPOINT ["entrypoint-tls.sh"]
CMD ["postgres"]
