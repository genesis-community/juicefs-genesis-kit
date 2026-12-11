# juicefs-genesis-kit

This kit deploys [JuiceFS](https://juicefs.com), a POSIX-compatible distributed file system, as a BOSH deployment using [Genesis](https://genesisproject.io). JuiceFS keeps file data in an object store and file metadata in a database, so the volume it serves needs both.

By default we put the data in the RustFS deployment of the same environment and the metadata in a PostgreSQL instance that the kit deploys beside the file system. The kit reads the RustFS address, CA, and access key from the RustFS exodus data, and it reads the RustFS secret key from Vault.

## Overview

- We serve an S3 gateway over the volume on port 9000, over https.

- We can also serve WebDAV on port 9007 and mount the volume with FUSE on the node itself.

- We keep metadata in the bundled PostgreSQL, or in an external metadata engine with the `external-meta` feature.

- We use RustFS as the default object store, or any S3-compatible store with the `external-s3` feature.

- We can encrypt file data on the client side with a generated RSA key and passphrase.

- We manage processes with BPM.

- We use Ubuntu Noble (24.04) stemcells by default, or Ubuntu Resolute (26.04) with the `resolute` feature.

- We run a single node, because the volume has one gateway and one bundled database.

- We license the kit under Apache 2.0.

## Features

We enable features in the environment file under `kit.features`.

| Feature | Description |
|---------|-------------|
| `ocfp` | OCFP-managed network, VM type, disk type, and reserved addresses |
| `external-meta` | Use an existing metadata database, and drop the bundled PostgreSQL |
| `external-s3` | Use an existing S3-compatible object store in place of RustFS |
| `webdav` | Serve the volume over WebDAV |
| `mount` | Mount the volume on the node |
| `encryption` | Encrypt file data before it leaves the node |
| `route-registrar` | Register the S3 gateway route with Cloud Foundry |
| `scale-small`, `scale-medium`, `scale-large` | VM footprints, of which we pick at most one |
| `resolute` | Ubuntu Resolute (26.04) stemcell with bpm 1.4.41 |

The blueprint refuses combinations that cannot work and says why. We cannot combine two scale features, a scale feature with `ocfp`, `external-s3` with `params.rustfs_env`, or `external-meta` with any of the bundled PostgreSQL parameters.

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

The pin file at `manifests/releases/juicefs.yml` names the final 0.1.0 release and its sha1. The GitHub repository is private, so a director that cannot reach it needs the tarball uploaded by hand. To deploy a locally built release, we upload it to the director and override the pin in the environment file.

```bash
genesis lab-juicefs b upload-release path/to/juicefs-0+dev.1.tgz
```

```yaml
releases:
  - name:    juicefs
    version: 0+dev.1
    url:     ~
    sha1:    ~
```

We have not yet confirmed that a live director accepts the null `url` and `sha1`, so the first deploy against a development release tells us.

## Spec tests

```bash
cd spec && go test ./...
prove spec/hooks
```

The Go specs start local vaults on ports in the 82xx range, so they can stall when another session holds those ports. The hook tests need `spruce` and `openssl` on the path, and they skip the cases that need a tool they cannot find.

## More

See [MANUAL.md](MANUAL.md) for parameters, features, addons, and operations, and [CHANGELOG.md](CHANGELOG.md) for what changed.
