umask 077
export SYNOPKG_PKGVAR SYNOPKG_PKGDEST SERVICE_PORT
export HOME="${SYNOPKG_PKGVAR}"
export PYTHONNOUSERSITE=1 MALLOC_ARENA_MAX=2
export PATH="${SYNOPKG_PKGDEST}/env/bin:/var/packages/python314/target/bin:${PATH}"

NETBOX_DIR="${SYNOPKG_PKGDEST}/share/netbox"
SERVICE_COMMAND="${SYNOPKG_PKGDEST}/env/bin/python ${NETBOX_DIR}/service.py"
SVC_CWD="${NETBOX_DIR}/netbox"
SVC_BACKGROUND=y
SVC_WRITE_PID=y
SVC_WAIT_TIMEOUT=45

# DSM 7 pipes both hooks through install_log. A failed database cleanup
# must stop the installer before it deletes instance.json and the local dump.
case "$0" in
    */postinst|*/postuninst) set -eo pipefail ;;
esac

# service_postuninst runs in a subshell. Set the DSM cleanup flag in its parent.
case "${SYNOPKG_PKG_STATUS}:${wizard_remove_all}" in
    UNINSTALL:true) wizard_delete_data=true ;;
esac

validate_preinst ()
{
    if [ "${SYNOPKG_PKG_STATUS}" = INSTALL ] && [ ! -f "${SYNOPKG_PKGVAR}/instance.json" ]; then
        # Check the server before creating any objects. Use the packaged client,
        # since DSM's psql and PostgreSQL are reserved for system services.
        result=$(PGPASSWORD="${wizard_pg_password}" /var/packages/postgresql/target/bin/psql \
            -X -w -h 127.0.0.1 -p 5433 -U "${wizard_pg_user}" -d postgres \
            -At -v ON_ERROR_STOP=1 -v db="${wizard_db}" <<'SQL'
SELECT CASE
    WHEN current_setting('server_version_num')::int NOT BETWEEN 150000 AND 179999
        THEN 'Use PostgreSQL 15 to 17 with the bundled version 17 backup client.'
    WHEN NOT EXISTS (SELECT FROM pg_available_extensions WHERE name = 'ltree')
        THEN 'NetBox requires ltree. Install a PostgreSQL build that includes this extension.'
    WHEN EXISTS (SELECT FROM pg_database WHERE datname = :'db')
      OR EXISTS (SELECT FROM pg_roles WHERE rolname = :'db')
        THEN 'Database or role already exists. Choose a new name.'
    ELSE 'ready'
END;
SQL
        ) || {
            echo "Cannot access PostgreSQL. Check the SynoCommunity package and administrator credentials."
            exit 1
        }
        if [ "$result" != ready ]; then
            echo "$result"
            exit 1
        fi
    fi
}

service_postinst ()
{
    env_dir="${SYNOPKG_PKGDEST}/env"
    unset PYTHONHOME PYTHONPATH
    /var/packages/python314/target/bin/python3 -m venv "${env_dir}"
    "${env_dir}/bin/python" -m pip --isolated install --no-compile --disable-pip-version-check --no-cache-dir \
        --no-index --no-deps --require-hashes --find-links "${NETBOX_DIR}/wheels" \
        -r "${NETBOX_DIR}/requirements.txt" >&2
    "${env_dir}/bin/python" -m pip check >&2
    "${env_dir}/bin/python" "${NETBOX_DIR}/bootstrap.py"
}

# The package target (including its Python environment) can be gone at postuninst.
netbox_uninstall_database ()
{
    if [ "${SYNOPKG_PKG_STATUS}" != UNINSTALL ] || [ "${wizard_remove_all}" != true ]; then
        return 0
    fi
    if [ -z "${wizard_pg_user}" ] || [ -z "${wizard_pg_password}" ]; then
        echo "Enter the PostgreSQL administrator username and password for full removal."
        exit 1
    fi

    local db result
    db=$(jq -er 'select(.port == 5433) | .database | strings |
        select(test("^[a-z][a-z0-9_]{0,62}\\z") and (startswith("pg_") | not))' \
        "${SYNOPKG_PKGVAR}/instance.json") || {
        echo "Cannot read a valid NetBox database name and port from instance.json. Restore it before full removal."
        exit 1
    }

    # Check again at postuninst. Refuse privileged or shared owners and
    # quote the configured name separately as a SQL value and an identifier.
    result=$(PGPASSWORD="${wizard_pg_password}" PGCONNECT_TIMEOUT=10 \
        /var/packages/postgresql/target/bin/psql -X -w -qAt \
        -h 127.0.0.1 -p 5433 -U "${wizard_pg_user}" -d postgres \
        -v ON_ERROR_STOP=1 -v db="$db" -v remove="$1" <<'SQL'
SELECT current_setting('is_superuser')::boolean AS admin, EXISTS (
    SELECT FROM pg_database d JOIN pg_roles r ON d.datdba = r.oid
    WHERE d.datname = :'db' AND r.rolname = :'db'
      AND NOT d.datistemplate AND d.datname <> 'postgres'
      AND NOT (r.rolsuper OR r.rolcreatedb OR r.rolcreaterole OR r.rolreplication OR r.rolbypassrls)
      AND NOT EXISTS (
          SELECT FROM pg_shdepend s
          WHERE s.refclassid = 'pg_authid'::regclass AND s.refobjid = r.oid
            AND s.dbid <> d.oid
            AND NOT (s.classid = 'pg_database'::regclass AND s.objid = d.oid)
      )
) AS dedicated
\gset
\if :admin
    \if :dedicated
        \if :remove
            DROP DATABASE :"db" WITH (FORCE);
            DROP ROLE :"db";
        \endif
        \echo ready
    \else
        \echo Check that the configured NetBox database exists and has a dedicated, unprivileged owner of the same name.
    \endif
\else
    \echo Use the PostgreSQL administrator account created during PostgreSQL setup.
\endif
SQL
    ) || {
        echo "PostgreSQL cleanup failed. Check the server, administrator credentials and package log."
        exit 1
    }
    if [ "$result" != ready ]; then
        echo "$result"
        exit 1
    fi
}

validate_preuninst ()
{
    netbox_uninstall_database false
}

service_postuninst ()
{
    netbox_uninstall_database true
}
