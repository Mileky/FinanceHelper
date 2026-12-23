SET LOCAL search_path = pg_catalog;
SET LOCAL password_encryption = 'scram-sha-256';
SELECT pg_advisory_xact_lock(hashtext('finance-helper:roles'));

DO $setup$
DECLARE
    name text;
    marker text := 'Finance Helper role for ' || current_database();
    item record;
BEGIN
    IF current_user NOT IN ('finance', 'postgres')
       OR current_database() NOT IN ('finance_dev', 'finance_restore_test', 'finance_disposable_test') THEN
        RAISE EXCEPTION 'Expected the bootstrap user and a dedicated Finance Helper database';
    END IF;
    IF to_regclass('public.goose_db_version') IS NULL AND EXISTS (
        SELECT FROM pg_class WHERE relnamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'Refusing to adopt a non-empty schema without Goose history';
    END IF;
    FOREACH name IN ARRAY ARRAY['finance_migrator', 'finance_api', 'finance_worker',
                                 'finance_outbox', 'finance_scheduler', 'finance_backup']
    LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = name) THEN
            EXECUTE format('CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS', name);
            EXECUTE format('COMMENT ON ROLE %I IS %L', name, marker);
        ELSIF EXISTS (
            SELECT FROM pg_roles r WHERE r.rolname = name AND (
                shobj_description(r.oid, 'pg_authid') IS DISTINCT FROM marker OR
                r.rolsuper OR r.rolcreatedb OR r.rolcreaterole OR r.rolreplication OR r.rolbypassrls OR NOT r.rolcanlogin OR
                EXISTS (SELECT FROM pg_auth_members m WHERE m.member=r.oid OR m.roleid=r.oid)
            )
        ) THEN
            RAISE EXCEPTION 'Unexpected role, privileges or membership for %', name;
        END IF;
    END LOOP;

    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC, finance_api, finance_worker, finance_scheduler, finance_outbox, finance_backup', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO finance_api, finance_worker, finance_scheduler, finance_outbox, finance_backup', current_database());
    EXECUTE format('GRANT CONNECT, CREATE, TEMPORARY ON DATABASE %I TO finance_migrator', current_database());
    ALTER SCHEMA public OWNER TO finance_migrator;
    REVOKE ALL ON SCHEMA public FROM PUBLIC, finance_api, finance_worker, finance_scheduler, finance_outbox, finance_backup;
    GRANT USAGE ON SCHEMA public TO finance_api, finance_worker, finance_scheduler, finance_outbox, finance_backup;

    FOR item IN
        SELECT c.relname, c.relkind FROM pg_class c
        WHERE c.relnamespace = 'public'::regnamespace AND c.relowner = current_user::regrole
          AND c.relkind IN ('r','v','S')
          AND NOT EXISTS (SELECT FROM pg_depend d WHERE d.classid='pg_class'::regclass
              AND d.objid=c.oid AND d.deptype IN ('e','i','a'))
    LOOP
        EXECUTE format('ALTER %s public.%I OWNER TO finance_migrator',
            CASE item.relkind WHEN 'v' THEN 'VIEW' WHEN 'S' THEN 'SEQUENCE' ELSE 'TABLE' END, item.relname);
    END LOOP;
    FOR item IN
        SELECT p.oid::regprocedure AS signature FROM pg_proc p
        WHERE p.pronamespace='public'::regnamespace AND p.proowner=current_user::regrole
          AND NOT EXISTS (SELECT FROM pg_depend d WHERE d.classid='pg_proc'::regclass
              AND d.objid=p.oid AND d.deptype='e')
    LOOP
        EXECUTE format('ALTER ROUTINE %s OWNER TO finance_migrator', item.signature);
    END LOOP;
END
$setup$;

\password finance_migrator
\password finance_api
\password finance_worker
\password finance_scheduler
\password finance_outbox
\password finance_backup
