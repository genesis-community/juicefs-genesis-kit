# Changelog

## 0.2.0

This release moves the kit from our own `juicefs` BOSH release to `juicefs-ocfp`, which is the upstream Cloud Foundry JuiceFS release with our jobs on top. The upgrade from 0.1.0 works in place, and the upgrade notes in `MANUAL.md` say what we saw when we ran it.

### Warning

Moving an environment with the bundled PostgreSQL to the `resolute` stemcell cannot be undone. The `resolute` feature changes the postgres release from 52 to 57.0.0, and the newer release migrates the data directory to PostgreSQL 18. Release 52 then refuses to start with the message `The downgrade of the database instance is not supported`. Before we add the feature to an environment that has data, we take a metadata dump with `genesis <env> do dump` and a backup of the database. The pre-deploy hook now stops that deploy, and any other deploy that would change the PostgreSQL major version, until we pin the current version with `params.postgres_version` or acknowledge the upgrade with `params.postgres_allow_major_upgrade`.

### Changed

- We made the kit record the major version of the bundled PostgreSQL in its exodus data as `postgres_version`, and we made the pre-deploy hook stop a deploy whose manifest asks for another major version. The message names both versions and the two params that move us forward. `params.postgres_version` replaces the kit's pin, and `params.postgres_allow_major_upgrade: true` acknowledges a one-way upgrade for one deploy. A move to an older version is always stopped, because PostgreSQL cannot downgrade. An environment that last deployed before the kit recorded the version is read from its recorded features. One without `resolute` is on 16, and one with `resolute` is on 16 or 18, so it needs the acknowledgement, or the pin of 16, before it can ask for 18. The deploy that follows records the version.

- We renamed the release the kit deploys from `juicefs` to `juicefs-ocfp`. The pin lives in `manifests/releases/juicefs-ocfp.yml` and names the published 0.2.0 release with its download address and checksum.

- We replaced our `juicefs-volume` and `juicefs-mount` jobs with upstream's `juicefs-volume` job. It formats the volume, mounts it through FUSE, and provides the `juicefs_mount` link that the gateway, WebDAV, and smoke-tests jobs consume. The mount is now always on, so the `mount` feature only chooses the mount point.

- We replaced the `metadata:url` secret of an external metadata engine with the params `metadata_type`, `metadata_host`, `metadata_database`, and `metadata_user`, and the optional `metadata_port` and `metadata_options`. The password stays in Vault at `metadata:password`. The check hook explains how to turn an old `metadata:url` into these params, and it never prints the password.

- We limited the metadata engines to PostgreSQL and MySQL, because the release supports nothing else. A volume on Redis, SQLite, or another engine cannot move to this kit version.

- We set the volume's trash retention, compression, and block size explicitly in the manifest, because the release defaults differ from the 0.1.0 defaults and the launcher applies the trash retention on every start.

- We pinned the bundled PostgreSQL to major version 16 on the Noble stemcell and to major version 18 on the `resolute` stemcell, so that an environment never changes its major version by accident. The pin matches what a fresh deploy of each postgres release gets.

- We made the blueprint hook create the encryption key for a new environment with the passphrase protecting it, in the traditional PEM format that the JuiceFS client reads, and we removed the unprotected key from `kit.yml`. The hook never replaces an existing key. The check hook now warns, and does not fail, when the key of an existing environment has no passphrase protection, because in that case the passphrase adds nothing, and anyone who can read the key from Vault can decrypt the volume.

- We refuse a deploy that sets `params.mount_read_only` with the `mount` feature, because upstream's mount has no read-only option.

- We moved the hook package versions to 0.2.0.

### Known limits

With the `ocfp` feature, the addresses come from the foundation's `juicefs_ip`, `juicefs_ip_smoke`, and `juicefs_ip_postgres` reservations, so one `ocfp` JuiceFS environment fits per foundation today.

### Added

- We added the param `backup_meta`, which sets the interval of the hourly metadata backups in seconds. The default is 3600, and 0 turns them off. The volume job owns the background jobs now, so it also owns these backups.

- We added the params `gateway_metrics_address`, `webdav_metrics_address`, and `mount_metrics_address`. The defaults are `127.0.0.1:9567`, `127.0.0.1:9568`, and `127.0.0.1:9569`, so the three processes on one VM no longer collide.

- We added the `rotate-keys` addon, which applies the object store keys of the deployed manifest to the file system. JuiceFS keeps the keys in the metadata, so a deploy of new keys changes nothing until the addon runs. The keys sit on a command line while that one command runs, and the audit log of the VM records the command.

- We added the `acceptance` addon, which runs the `juicefs-acceptance-tests` errand with the `cf-volume-service` feature.

- We added the `cf-volume-service` feature, which serves the volume to Cloud Foundry apps as a volume service. It runs the `juicefs-broker` job and the `register-broker`, `deregister-broker`, and `juicefs-acceptance-tests` errands on the juicefs node, and it shares the `juicefs_mount` link with the Diego cells. It drops the S3 gateway and the smoke-tests errand, and the blueprint refuses it with `webdav` or `route-registrar`. The matching `juicefs-volume-services` feature of the cf kit adds the volume driver to the cells. The params are `cf_deployment_env`, `cf_deployment_type`, `cf_volume_uid`, `cf_volume_gid`, `broker_name`, `cf_ca_certificates`, and `cf_skip_ssl_validation`.

- We made the post-deploy hook register the broker after each deploy of a `cf-volume-service` environment.

- We made the `smoke` and `mc` addons refuse an environment that runs no gateway, and they point at the `acceptance` addon instead.

### Fixed

- We stopped `params.postgres_ip` from adding a second network entry to the postgres group when the `ocfp` feature is off. BOSH refused that manifest, and the volume's metadata host kept the wrong address.

- We made the `status` and `dump` addons run against the volume job's layout, and the `dump` addon no longer needs the S3 gateway. A metadata dump masks the object store secret key and the session token, and nothing else. It keeps the access key in clear text and the volume's stored encryption key blob, so we treat the file as sensitive.

## 0.1.0

We added the initial JuiceFS kit. It deploys our `juicefs` release as one instance with the volume and gateway jobs and a `smoke-tests` errand, with RustFS or an external S3 store for file data and a bundled PostgreSQL or an external engine for metadata.

- The features were `ocfp`, `external-meta`, `external-s3`, `webdav`, `mount`, `encryption`, `route-registrar`, `scale-small`, `scale-medium`, `scale-large`, and `resolute`.

- The addons were `smoke`, `status`, `mc`, and `dump`.

- The check and pre-deploy hooks refused a deploy when RustFS had no exodus data, and the blueprint refused feature and param combinations that cannot work.
