# juicefs-genesis-kit

This kit deploys [JuiceFS](https://juicefs.com), a POSIX-compatible distributed file system, as a BOSH deployment using [Genesis](https://genesisproject.io). JuiceFS keeps file data in an object store and file metadata in a database, so the volume it serves needs both.

By default we put the data in the RustFS deployment of the same environment and the metadata in a PostgreSQL instance that the kit deploys beside the file system. The kit reads the RustFS address, CA, and access key from the RustFS exodus data, and it reads the RustFS secret key from Vault.

## Overview

- We serve an S3 gateway over the volume on port 9000, over https.

- We can also serve WebDAV on port 9007, and the node always mounts the volume with FUSE through upstream's `juicefs-volume` job.

- We can serve the volume to Cloud Foundry apps as a volume service with the `cf-volume-service` feature.

- We keep metadata in the bundled PostgreSQL, or in an external PostgreSQL or MySQL server with the `external-meta` feature. We support no other metadata engine.

- We use RustFS as the default object store, or any S3-compatible store with the `external-s3` feature.

- We can encrypt file data on the client side with a generated RSA key and passphrase.

- We manage processes with BPM.

- We use Ubuntu Noble (24.04) stemcells by default, or Ubuntu Resolute (26.04) with the `resolute` feature. Moving a bundled-PostgreSQL environment to Resolute cannot be undone, so the manual tells us to take a metadata dump and a database backup first.

- We deploy the `juicefs-ocfp` release, which is the upstream Cloud Foundry JuiceFS release with our jobs on top.

- We run a single node, because only one client of a volume may run its background jobs.

- We license the kit under Apache 2.0.

## Features

We enable features in the environment file under `kit.features`.

| Feature | Description |
|---------|-------------|
| `ocfp` | OCFP-managed network, VM type, disk type, and reserved addresses |
| `external-meta` | Use an existing metadata database, and drop the bundled PostgreSQL |
| `external-s3` | Use an existing S3-compatible object store in place of RustFS |
| `webdav` | Serve the volume over WebDAV |
| `mount` | Choose the mount point of the volume on the node |
| `encryption` | Encrypt file data before it leaves the node |
| `route-registrar` | Register the S3 gateway route with Cloud Foundry |
| `scale-small`, `scale-medium`, `scale-large` | VM footprints, of which we pick at most one |
| `resolute` | Ubuntu Resolute (26.04) stemcell, bpm 1.4.41, and PostgreSQL 18 |
| `cf-volume-service` | Serve the volume to Cloud Foundry apps, and drop the S3 gateway |

The blueprint refuses combinations that cannot work and says why. We cannot combine two scale features, a scale feature with `ocfp`, `external-s3` with `params.rustfs_env`, `external-meta` with any of the bundled PostgreSQL parameters, or `cf-volume-service` with `webdav` or `route-registrar`.

## Addons

We run addons with `genesis <env> do <addon>`. The kit provides `smoke`, `status`, `mc`, `dump`, `rotate-keys`, and `acceptance`. The `smoke` and `mc` addons need the S3 gateway, and `acceptance` needs the `cf-volume-service` feature.

## Cloud Foundry volume service

With the `cf-volume-service` feature, the node runs the broker, and the Diego cells mount the volume through the shared `juicefs_mount` link. The environment has to deploy to the same BOSH director as CF, because BOSH shares links only within one director. We deploy CF first, then this environment, then CF again with the `juicefs-volume-services` feature of the cf kit, and then we run the `acceptance` addon. The manual has the details. The environment runs no S3 gateway, WebDAV, or smoke-tests errand.

## Upgrading from 0.1.0

The upgrade to 0.2.0 worked in place in the lab, and it kept the data, the trash setting, and the volume configuration. The manual has the steps. We take a metadata dump before we upgrade, and we never add the `resolute` feature to a bundled-PostgreSQL environment without a dump and a database backup, because the newer postgres release migrates the data directory and the move cannot be undone. The pre-deploy hook enforces this, because it stops any deploy that would change the PostgreSQL major version that the last deploy recorded. We pin the current version with `params.postgres_version`, or we acknowledge the one-way upgrade with `params.postgres_allow_major_upgrade`.

## Deploying against RustFS

We deploy RustFS first, in the same environment name, and then JuiceFS. The check and pre-deploy hooks stop with a plain message when RustFS has no exodus data, so we find out before BOSH does any work.

```yaml
---
kit:
  name:    juicefs
  version: latest
  features:
    - ocfp

genesis:
  env: lab-juicefs

params:
  volume_name: lab
```

```mermaid
flowchart LR
  client[Client] -->|S3, WebDAV, FUSE| node[juicefs node]
  node -->|metadata| pg[(PostgreSQL)]
  node -->|file data| rustfs[(RustFS)]
  node -.->|exodus and Vault| genesis[Genesis]
```

We can point at a different RustFS deployment with `params.rustfs_env`, and at a different Vault prefix with `params.rustfs_vault_prefix`.

## Deploying a development release

The pin file at `manifests/releases/juicefs-ocfp.yml` names the published `juicefs-ocfp` 0.2.0 release with its download address and checksum, so a normal deploy needs no upload from us. To deploy one version of a locally built release instead, we upload it to the director and override the pin in the environment file.

```bash
genesis lab-juicefs b upload-release path/to/juicefs-ocfp-0+dev.3.tgz
```

```yaml
releases:
  - name:    juicefs-ocfp
    version: 0+dev.3
    url:     ~
    sha1:    ~
```

The lab upgrade ran on `latest` with release `0+dev.3` uploaded to the director, and we have not tried the null `url` and `sha1` override on a live director.

## Spec tests

```bash
cd spec && go test ./...
prove spec/hooks
```

The Go specs start local vaults on ports in the 82xx range, so they can stall when another session holds those ports. The hook tests need `spruce` and `openssl` on the path, and they skip the cases that need a tool they cannot find.

## More

See [MANUAL.md](MANUAL.md) for parameters, features, addons, and operations, and [CHANGELOG.md](CHANGELOG.md) for what changed.
