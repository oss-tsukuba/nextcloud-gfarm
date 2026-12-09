# For developers

This is a part of the documents of [Nextcloud-Gfarm](../README.md).

- For Gfarm docker/dev environment
  - run `ln -s <path to gfarm/docker/dev/mnt/COPY_DIR> /work/gfarm-dev`
  - and run `mkdir /work/nextcloud-gfarm-home/` (and change its owner to you)
  - and run `make init-dev`
  - and run `./copy_home_files.sh` to copy files into containers
- or create `template-override.env` for your environment, and run `make init`
- To use apt-cacher-ng, add
  "jwt-server,www.nextcloud.com,www.startpage.com,www.eff.org,www.edri.org" to
  no_proxy

- How to change Nextcloud-Gfarm version
  - update `version.sh`
  - update `RELNOTES.md` (the version and the release date)
  - update
    `nextcloud/app-gfarm/html/custom_apps/files_external_gfarm/appinfo/info.xml`:`version`
  - `git tag -a <VERSION> -m 'v<VERSION>'`
  - `git push origin <VERSION>`

- Static checks (`test/lint.sh`)
  - GitHub Actions (`.github/workflows/lint.yml`) runs them on push to
    master and on pull requests: `bash -n`/`sh -n` and shellcheck
    (severity: warning, see `.shellcheckrc`) for shell scripts, and
    `php -l` on PHP 8.0 to 8.5.
  - run `test/lint.sh` locally before committing (it uses the
    koalaman/shellcheck Docker image if shellcheck is not installed).
  - `SHELLCHECK_SEVERITY=style test/lint.sh` shows more suggestions.

- Regression test (`test/regression.sh`)
  - Use a test environment (not a production environment): the test
    unmounts and mounts the storage several times, creates and deletes
    test storages, and temporarily replaces gfstatus and gfsched in the
    container (`INTRUSIVE=0` to skip these tests).
  - Prepare a Nextcloud test user who has a Gfarm external storage that
    can be mounted (e.g. XOAUTH2+jwt-agent with `JWT_SERVER_URLS`).
  - Avoid accessing the test environment (e.g. with a web browser) while
    the test runs; other requests may interfere with some tests.
  - run:

    ```bash
    NC_URL=http://localhost:<port> NC_USER=<user> NC_PASS_FILE=<file> \
    NC_MOUNT=/<mount point> NC_CONTAINER=nextcloud-gfarm-nextcloud-1 \
    test/regression.sh
    ```

- Regression test with a minimal Gfarm (`test/ci/run.sh`)
  - GitHub Actions (`.github/workflows/regression.yml`) runs
    `test/regression.sh` on push to master and on pull requests with a
    minimal Gfarm file system in a container (`test/ci/gfarm-server`:
    gfmd, gfsd and PostgreSQL, Gfarm shared key with TLS).  The tests
    only for XOAUTH2+jwt-agent are skipped.
  - run locally: `test/ci/run.sh` (build, start, test and remove the
    containers; `KEEP=1` to keep them, `test/ci/run.sh down` to remove
    them).  It uses the docker compose project `nc-ci`, port 59180 and
    `test/ci/work`.
  - `test/ci/run.sh` shares `secrets/` in the top directory with
    Nextcloud-Gfarm started by `make` in the same directory.  It
    creates `secrets/db_password` and
    `secrets/nextcloud_admin_password` with random values if they do
    not exist, and does not modify existing ones.  It also overwrites
    `nextcloud/commit_hash.sh`.  The containers, the volumes, the
    networks and the image are separated.

- How to upgrade Nextcloud version
  - update `template-common.env`:`NEXTCLOUD_VERSION`
  - update
    `nextcloud/app-gfarm/html/custom_apps/files_external_gfarm/appinfo/info.xml`:`max-version`
  - follow the [Upgrade to a newer
    Nextcloud](operation.md#upgrade-to-a-newer-nextcloud) section
  - test Nextcloud-Gfarm
    - check `Administration settings` -> `Overview`
    - check `External storage` -> `Add storage` -> `Gfarm`
      - add new Gfarm folder
      - change the existing Gfarm folder (change Gfarm directory)
      - check if the old directory was automatically unmounted (use `df`
        command)
    - check logs (`Logging`)
    - run the regression test (`test/regression.sh`)
  - also set up a new environment from scratch with the new version, and test it
  - If the source is modified for the new version, also set up new environments
    with the previous Nextcloud versions, and test them to check compatibility
