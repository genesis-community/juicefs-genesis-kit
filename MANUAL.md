# JuiceFS Genesis Kit Manual

This manual covers the parameters, features, addons, and day-to-day operations of the JuiceFS kit. The README gives the short tour, and this file gives the detail.

## Requirements

We need a BOSH director with a cloud config that offers a network, a VM type, and a disk type for the deployment, a Vault for the generated secrets, and the `juicefs-ocfp` release available to the director. By default we also need a RustFS deployment under the same environment name, because that is where the volume keeps its file data.

The kit needs Genesis 3.1.0 or later. It pins the Ubuntu Noble stemcell, PostgreSQL release 52 with PostgreSQL 16, and bpm 1.4.22. The `resolute` feature moves the stemcell to Ubuntu Resolute, PostgreSQL release 57.0.0 with PostgreSQL 18, and bpm 1.4.41.

The kit deploys the `juicefs-ocfp` release, which is the upstream Cloud Foundry JuiceFS release plus our gateway, WebDAV, and smoke-tests jobs. Until the final release exists, the pin names `latest`, so the director has to hold a `juicefs-ocfp` release that we uploaded ourselves.

## Overview

One `juicefs` instance runs the volume and its gateway. Upstream's `juicefs-volume` job formats the volume on first start, mounts it through FUSE on the node, and publishes the `juicefs_mount` link. The `juicefs-gateway` job serves S3 over https, and the optional `juicefs-webdav` job serves WebDAV. Both jobs consume that link. A `smoke-tests` errand checks each enabled interface.

With the `cf-volume-service` feature, the node runs the broker for a Cloud Foundry volume service in place of the gateway, and the Diego cells consume the shared link.

```mermaid
flowchart TB
  subgraph vm[juicefs instance]
    vol[juicefs-volume]
    gw[juicefs-gateway]
    dav[juicefs-webdav]
  end
  gw -->|juicefs_mount link| vol
  dav -->|juicefs_mount link| vol
  vol -->|metadata| pg[(PostgreSQL)]
  vol -->|file data| s3[(RustFS or external S3)]
```

## Required Config

The kit needs a cloud config. The blueprint, manifest, and check hooks read it, so `genesis check` fails early when the network, VM type, or disk type is missing.

## Params

### Core

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `volume_name` | `juicefs` | Name of the JuiceFS volume |
| `bucket_name` | the volume name | Bucket that holds the file data |
| `juicefs_domain` | `juicefs.bosh` | DNS name on the API certificate and in the URLs |
| `juicefs_network` | `juicefs` | Cloud config network |
| `juicefs_vm_type` | `default` | Cloud config VM type |
| `juicefs_disk_type` | `default` | Cloud config disk type |
| `ip` | none | Static address of the node, a single IP |
| `availability_zones` | the cloud config zones | Zones for the node |
| `stemcell_os` | `ubuntu-noble` | Stemcell operating system |
| `stemcell_version` | `latest` | Stemcell version |
| `errand_vm_type` | the juicefs VM type | VM type of the smoke-tests errand |
| `smoke_timeout_secs` | `30` | Time the smoke tests wait for each interface |

### Object store

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `rustfs_env` | the environment name | Environment whose RustFS exodus data we read |
| `rustfs_vault_prefix` | the RustFS secrets path | Vault prefix that holds the RustFS credentials |
| `object_store_ca` | empty | PEM CA for the object store, used with `external-s3` |

### Volume tuning

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `block_size` | `4096` | Block size in KiB |
| `compress` | `none` | Compression algorithm |
| `trash_days` | `1` | Days that deleted files stay in the trash |
| `capacity` | `0` | Volume quota in GiB, where 0 means none |
| `inodes` | `0` | Inode quota, where 0 means none |
| `hash_prefix` | `false` | Hash object name prefixes |
| `cache_size` | `1024` | Local cache size in MiB, for the gateway |
| `upload_limit`, `download_limit` | `0` | Bandwidth limits in Mbps, where 0 means none |
| `backup_meta` | `3600` | Seconds between metadata backups, where 0 turns them off and any other value runs from 300 to 31536000 |

The volume job applies the trash retention, compression, and block size from these params on every start, so we keep them set. The release defaults are 0 days of trash and `lz4` compression, which differ from the kit defaults. The kit has no param for free-form format options, because the release no longer takes them.

### Gateway and WebDAV

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `gateway_port` | `9000` | S3 gateway port |
| `gateway_read_only` | `false` | Serve the gateway read only |
| `gateway_multi_buckets` | `false` | Expose top-level directories as buckets |
| `gateway_metrics_address` | `127.0.0.1:9567` | Address of the gateway's metrics endpoint |
| `webdav_metrics_address` | `127.0.0.1:9568` | Address of the WebDAV metrics endpoint, with the `webdav` feature |
| `mount_metrics_address` | `127.0.0.1:9569` | Address of the mount's metrics endpoint |
| `webdav_port` | `9007` | WebDAV port, with the `webdav` feature |
| `webdav_read_only` | `false` | Serve WebDAV read only |
| `mount_point` | `/var/vcap/store/juicefs-mount/mnt` | Mount path, with the `mount` feature |

The three metrics endpoints listen on loopback by default. A Prometheus kit that scrapes them from another VM needs routable addresses in these params. The kit refuses `mount_read_only`, because upstream's mount has no read-only option.

### Bundled PostgreSQL

These apply unless `external-meta` is on.

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `postgres_ip` | none | Static address of the database, a single IP |
| `postgres_vm_type` | the juicefs VM type | VM type |
| `postgres_disk_type` | the juicefs disk type | Disk type |
| `postgres_port` | `5432` | Listen port |
| `postgres_version` | `16` on Noble, `18` on `resolute` | Major version of PostgreSQL, which replaces the kit's pin |
| `postgres_allow_major_upgrade` | `false` | Acknowledges a one-way move to a newer major version, for one deploy |

The kit records the major version of every deploy in its exodus data as `postgres_version`. The pre-deploy hook compares the version that the manifest asks for with the recorded one, and it stops the deploy when they differ. The message names both versions and offers two ways forward. We pin the current version with `postgres_version`, or we take the upgrade on purpose with `postgres_allow_major_upgrade: true`, after a metadata dump and a database backup. The deploy then records the new version, and we remove the acknowledgement, so that the next surprise stops again. A move to an older version is stopped whatever the acknowledgement says, because PostgreSQL cannot downgrade a data directory, and the fix is to pin the version of the data. An environment with no earlier deploy, and an environment on `external-meta`, pass without any of this. The blueprint refuses both params with `external-meta`.

An environment that last deployed before the kit recorded the version has no `postgres_version` in its exodus data, so the hook reads the features that deploy recorded. Without `resolute`, the data is on 16, and the hook stops a move to 18 as it would any other. With `resolute`, the data is on 16 or 18, because the kit pinned 18 but an environment could pin 16 itself, and the hook cannot tell which. It lets a request for 16 through, because an older version cannot change newer data silently. It stops a request for 18 until we set `postgres_version: 16`, if the data is on 16, or set the acknowledgement, if the data is on 18 already or the move is intended. After that deploy the exodus data holds the version.

### Route registrar

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `api_route_prefix` | `s3` | Host prefix of the gateway route under the CF system domain |

### External metadata engine

These apply with `external-meta`, and the blueprint and the check hook refuse a missing required param.

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `metadata_type` | none, required | `postgres` or `mysql`, because the release supports nothing else |
| `metadata_host` | none, required | Bare host name or address, without brackets, a scheme, a port, or a path |
| `metadata_database` | none, required | Database name |
| `metadata_user` | none, required | Database user |
| `metadata_port` | `5432` for PostgreSQL, `3306` for MySQL | Port of the engine |
| `metadata_options` | empty | Connection options, which never carry a password |

The password is the only secret, and it lives in Vault at `metadata:password`.

### Cloud Foundry volume service

These apply with `cf-volume-service`.

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `cf_deployment_env` | this environment | Environment of the CF deployment |
| `cf_deployment_type` | `cf` | Deployment type of the CF deployment |
| `cf_volume_uid`, `cf_volume_gid` | `2000` | Owner and group of every service instance directory |
| `broker_name` | `juicefs` | Name of the broker in Cloud Foundry |
| `cf_ca_certificates` | none | Extra CA certificates that the errands trust |
| `cf_skip_ssl_validation` | `false` | Skip TLS verification of Cloud Foundry |

### OCFP

With the `ocfp` feature, the network is `net-juicefs`, the VM type is `vm-juicefs`, and the disk type is `disk-juicefs`. The node and database addresses come from the reserved addresses of the first subnet, so `ip` and `postgres_ip` are refused.

## Features

### ocfp

We take the OCFP names for the network, VM type, and disk type, and we take the node, smoke-test, and database addresses from the reserved addresses. The blueprint refuses `ip` and `postgres_ip` here.

Those reservations are the foundation's `juicefs_ip`, `juicefs_ip_smoke`, and `juicefs_ip_postgres`, and the blueprint takes them from the first matching subnet. A second `ocfp` JuiceFS environment on the same foundation would claim the same three addresses, so today one `ocfp` JuiceFS environment fits per foundation. An environment that needs a second one leaves out `ocfp` and sets `ip`, `postgres_ip`, and its own cloud config names.

### external-meta

We drop the bundled PostgreSQL and take the engine from the `metadata_*` params, with the password in Vault at `metadata:password`. The engine has to be PostgreSQL or MySQL. The blueprint refuses the bundled database parameters, and the check hook says what is wrong with each param. When an environment still has the `metadata:url` secret of kit 0.1.0, the check hook names the params that the URL stands for, without printing its password.

### external-s3

We take the object store endpoint, bucket, and keys from Vault in place of the RustFS exodus data. The blueprint refuses `rustfs_env` and `rustfs_vault_prefix`, and the RustFS checks are skipped.

### webdav

We add the `juicefs-webdav` job and a generated user and password, and we point the smoke tests at it. The server uses the API certificate.

### mount

Upstream's `juicefs-volume` job always mounts the volume, so this feature only chooses the mount point and publishes it in the exodus data. The smoke-tests errand runs on its own VM, so it cannot check the mount. We check it with the `status` addon. The blueprint refuses `mount_read_only` here.

### encryption

We generate an RSA key and a passphrase and give them to the volume. We keep both in Vault, and we lose the data if we lose them.

The blueprint hook creates the key for a new environment, encrypted with the passphrase in the traditional PEM format that the JuiceFS client reads. Neither the key nor the passphrase appears on a command line or in the output. The hook never replaces an existing key, because the volume was formatted with it.

An environment that formatted its volume under an earlier kit holds a key that no passphrase protects, and the check hook warns about it without failing. The warning tells us that the passphrase adds nothing, and that anyone who can read the key from Vault can decrypt the volume's data. A volume cannot change its key, so we keep Vault access to that path narrow.

### route-registrar

We register the gateway route with Cloud Foundry through the route registrar and NATS TLS. We do not register a WebDAV route.

### scale-small, scale-medium, scale-large

We set the VM size of the node with these. We pick at most one, and none of them with `ocfp`.

### resolute

We move the deployment to the Ubuntu Resolute stemcell, bpm 1.4.41, and, for the bundled database, PostgreSQL release 57.0.0 with PostgreSQL 18. The blueprint refuses a different `stemcell_os` with this feature, and refuses `stemcell_os: ubuntu-resolute` without it. The pre-deploy hook checks the merged manifest as well.

Adding this feature to an environment that has the bundled PostgreSQL cannot be undone. The newer postgres release migrates the data directory from PostgreSQL 16 to 18, and release 52 then refuses to start with the message `The downgrade of the database instance is not supported`. Before we add the feature, we take a metadata dump with `genesis <env> do dump` and a backup of the database. We also change the stemcell in a deploy of its own, apart from any other change, so that a failure points at one cause.

The kit pins the PostgreSQL major version on both stemcells, so that an environment never changes major version by accident, and the pre-deploy hook stops a deploy that would change the version that the last deploy recorded. An environment on PostgreSQL 16 that adds `resolute` therefore stops with a message, and it either sets `postgres_version: 16` to stay on 16 with the newer release, or sets `postgres_allow_major_upgrade: true` to take the move to 18. The bundled PostgreSQL section has the details. A rollback that deploys release 57.0.0 without the pin moves the data to 18 and then fails the pin of 16.

### cf-volume-service

We serve the volume to Cloud Foundry apps as a volume service. The node runs the `juicefs-broker` job, and the `register-broker`, `deregister-broker`, and `juicefs-acceptance-tests` errands run on the same node, with no errand VM. The volume job shares its `juicefs_mount` link, and the `juicefs-volume-driver` job on the Diego cells consumes it, so the cells mount the volume with the same metadata, storage, and encryption settings. The cf kit adds that driver with its `juicefs-volume-services` feature.

An environment with this feature holds application volumes only, so the feature drops the S3 gateway, the smoke-tests errand, and the exodus keys `s3_url` and `access_key`. The blueprint refuses `webdav` and `route-registrar` with it. The `smoke` and `mc` addons refuse the environment, and the `acceptance` addon takes their place.

The environment has to deploy to the same BOSH director as the Cloud Foundry deployment, because BOSH shares links only within one director. The check hook reads the CF exodus data of the environment that `cf_deployment_env` names, and it refuses a deploy when that data is missing or lacks the admin credentials or the apps domain.

The deploy order matters, so we follow these steps.

1. Deploy CF, so that its exodus data exists.

2. Deploy this environment. The post-deploy hook runs `register-broker`, and Cloud Controller accepts the broker with a warning while volume services are still off.

3. Deploy CF again with its `juicefs-volume-services` feature. That adds the driver to the cells, which restarts them, and turns on volume services.

4. Run `genesis <env> do acceptance`, which binds a volume to a test app.

Before we remove the feature, we run `genesis <env> b run-errand deregister-broker`, so that Cloud Controller forgets the broker. The broker password in Vault at `broker:password` may rotate, because the post-deploy hook registers the broker again after every deploy.

## Secrets

| Vault path | Keys | Used for |
|------------|------|----------|
| `gateway` | `root_user`, `root_password` | S3 gateway login, unless `cf-volume-service` |
| `postgres` | `password` | Bundled database, unless `external-meta` |
| `metadata` | `password` | Existing metadata engine, with `external-meta` |
| `object-store` | `bucket`, `access_key`, `secret_key` | Object store, with `external-s3` |
| `broker` | `password` | Broker login for Cloud Controller, with `cf-volume-service` |
| `webdav` | `user`, `password` | WebDAV login, with `webdav` |
| `encryption` | `passphrase` | Volume encryption, with `encryption` |
| `encryption/rsa` | `private`, `public` | Volume encryption, with `encryption`, protected by the passphrase for a new environment |
| `certs/ca` | certificate and key | Kit CA, valid for ten years |
| `certs/api` | certificate and key | API certificate, valid for two years |

## Exodus Data

The kit publishes `ips`, `instances`, `domain`, `volume_name`, `s3_url`, `meta_url`, `meta_password`, `access_key`, `ca`, and `encrypted`. With `webdav` it adds `webdav_url`, and with `mount` it adds `mount_point`. With `cf-volume-service` it drops `s3_url` and `access_key`, and it adds `cf_volume_service_deployment`, `cf_volume_service_link`, `cf_volume_service_all_squash`, `cf_volume_service_release_version`, and `cf_volume_service_broker_name`, which the cf kit reads.

## Addons

We run addons with `genesis <env> do <addon>`.

### smoke (s)

We run the `smoke-tests` errand against every enabled interface.

### status (t)

We run `juicefs status` on the node and print the volume settings and sessions.

### mc (m)

We set up an `mc` alias for the gateway. The addon passes the password on standard input, so it never shows up on a command line, and it installs the kit CA so that `mc` verifies the certificate.

### dump (d)

We run the launcher's `admin dump` action on the node, with or without the S3 gateway and whether or not the volume is mounted. It writes a gzip-compressed metadata dump under `/var/vcap/data/juicefs-volume/dump/` and prints the `genesis <env> b scp` command that copies it out. The release must include the launcher's `admin dump` action.

The dump masks the object store secret key and the session token, and nothing else. It keeps the object store access key in clear text, and it keeps the volume's stored encryption key blob. It also holds every file name and the whole directory tree, so we treat the file as sensitive, and we copy it only to a place that we trust.

### rotate-keys (r)

We apply the object store keys of the deployed manifest to the file system. JuiceFS saves the keys in its metadata, so a deploy of new keys changes nothing until this addon runs. The order of a rotation matters, so we follow these steps.

1. Create the new keys in the object store, and keep the old keys valid.

2. Put the new keys where the kit reads them, and deploy.

3. Run `genesis <env> do rotate-keys`, and check that it succeeds. JuiceFS tests the new keys against the object store first, and it saves nothing when the test fails.

4. Wait at least a minute, so that every running mount switches to the new keys, and then revoke the old keys.

The new keys sit on the command line of one process on the node for a second or two, so the node has to be one that no one else shares. The audit log of the VM records that command, so the secret key stays in `/var/log/audit/audit.log.1` until the log rotates away. Only root can read that file. The addon always prints `session-token: updated`, even when the environment has no session token.

### acceptance (a)

We run the `juicefs-acceptance-tests` errand, which pushes an app to Cloud Foundry, binds a JuiceFS volume to it, and checks that a file survives an app restart. The addon needs the `cf-volume-service` feature, and CF with its `juicefs-volume-services` feature.

## Operational Tasks

### First Deploy

We deploy RustFS first, then run `genesis <env> add-secrets` and `genesis <env> deploy`. The first start formats the volume, and `genesis <env> do smoke` confirms each interface.

### Rotating the API Certificate

We run `genesis <env> rotate-secrets certs/api` and redeploy. The pre-deploy hook refuses a deploy when the certificate does not name the node address.

### Checking the Deployment

We run `genesis <env> b instances` to see the node and `genesis <env> do status` for the volume. The `status` addon masks the access key.

### Stopping the Node

A stop of the volume job waits up to 30 seconds for JuiceFS to exit when a file is still open on the mount, and it logs an ERROR line even though the flush succeeded first. We read that line as a slow stop and not as a failure.

## Upgrading from Kit 0.1.0

Kit 0.2.0 changes the release from `juicefs` to `juicefs-ocfp`. We ran the upgrade in the lab on an environment with the bundled PostgreSQL, RustFS, the `webdav` and `mount` features, and the Noble stemcell. The environment file needed no change, and `genesis check` passed with the 0.1.0 file as it was, because the kit keeps its param names and its Vault paths.

The deploy updated the VM in place and did not recreate it. The volume kept its UUID, bucket, block size, compression, and trash days, and every file we wrote before the upgrade read back with the same checksum through the mount, the S3 gateway, and WebDAV. The `Setting` block of the metadata dump was the same before and after, apart from the session counter. The kit sets the trash days and the compression explicitly, which is what kept them, because the release defaults differ.

The first deploy compiles JuiceFS 1.4.2 from source on a compile VM, which took about four minutes. A second deploy with no change finished at once.

The things we could not test are an encrypted volume, a metadata engine other than the bundled PostgreSQL, and the old-key messages of the check hook.

Before we upgrade, we follow these steps.

1. Take a metadata dump with `genesis <env> do dump` on the old kit, and copy it off the node. The old kit has this addon too.

2. Check that the metadata engine is PostgreSQL or MySQL. A volume on Redis, SQLite, or another engine cannot move to this kit version.

3. Check that an external engine has its params. The 0.1.0 secret `metadata:url` is gone, and the check hook prints the params that it stands for.

4. Upgrade on the stemcell we already run. We do not add the `resolute` feature in the same deploy.

5. Run `genesis <env> do smoke` and `genesis <env> do status` after the deploy.

We keep the dump from step 1 as the way back. A rollback to kit 0.1.0 failed in the lab once the environment had moved to the `resolute` stemcell, because release 52 would not start on the migrated data directory.

### Moving to the resolute stemcell

Adding `resolute` to an environment with the bundled PostgreSQL cannot be undone when it moves the data from PostgreSQL 16 to 18, as the `resolute` feature section says. The pre-deploy hook stops that deploy until we choose. To stay on 16, we set `postgres_version: 16`, and the move to Resolute leaves the data alone. To take the move to 18, we take a metadata dump and a database backup first, and we set `postgres_allow_major_upgrade: true` for that deploy. We do this change in a deploy of its own.

## Troubleshooting

When `genesis check` says there is no RustFS exodus data, we deploy RustFS under the same environment name, or set `params.rustfs_env`. When the deploy refuses a certificate, we rotate `certs/api`. The README describes a development release that needs the `url` and `sha1` override.

When the postgres job fails with `The downgrade of the database instance is not supported`, the data directory is already at a newer major version than the release or the pin asks for. We set `databases.version` of the postgres job to the version of the data, as the manifest in `manifests/releases/postgres-resolute.yml` does for 18, and we deploy again.

When `rotate-keys` says that it kept the current keys, JuiceFS could not write a test object with the new ones, and the error above the message says why.

## Unconfirmed Behavior

We have not yet exercised the following on a live deployment.

- We have not tried an encrypted volume on release 0.2.0.

- We have not tried a metadata engine other than the bundled PostgreSQL, including MySQL and an external server.

- We have not tried the check hook's messages for a 0.1.0 environment that has the `metadata:url` secret.

- We have not run the `mc` addon, because the lab bastion has no `mc` binary.

- We have not run the `cf-volume-service` feature against a live CF deployment, or the matching feature of the cf kit.

- We have not deployed a development release with a null `url` and `sha1`.
