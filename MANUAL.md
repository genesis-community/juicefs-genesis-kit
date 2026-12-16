# JuiceFS Genesis Kit Manual

This manual covers the parameters, features, addons, and day-to-day operations of the JuiceFS kit. The README gives the short tour, and this file gives the detail.

## Requirements

We need a BOSH director with a cloud config that offers a network, a VM type, and a disk type for the deployment, a Vault for the generated secrets, and the JuiceFS release available to the director. By default we also need a RustFS deployment under the same environment name, because that is where the volume keeps its file data.

The kit needs Genesis 3.1.0 or later. It pins the Ubuntu Noble stemcell and bpm 1.4.22, and the `resolute` feature moves both to Ubuntu Resolute and bpm 1.4.41.

## Overview

One `juicefs` instance runs the volume and its gateway. The `juicefs-volume` job formats the volume on first start and publishes the `juicefs` link. The `juicefs-gateway` job serves S3 over https, and the optional `juicefs-webdav` and `juicefs-mount` jobs share the same volume. A `smoke-tests` errand checks each enabled interface.

```mermaid
flowchart TB
  subgraph vm[juicefs instance]
    vol[juicefs-volume]
    gw[juicefs-gateway]
    dav[juicefs-webdav]
    mnt[juicefs-mount]
  end
  gw --> vol
  dav --> vol
  mnt --> vol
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
| `cache_size` | `1024` | Local cache size in MiB |
| `upload_limit`, `download_limit` | `0` | Bandwidth limits, where 0 means none |

### Gateway and WebDAV

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `gateway_port` | `9000` | S3 gateway port |
| `gateway_read_only` | `false` | Serve the gateway read only |
| `gateway_multi_buckets` | `false` | Expose top-level directories as buckets |
| `webdav_port` | `9007` | WebDAV port, with the `webdav` feature |
| `webdav_read_only` | `false` | Serve WebDAV read only |
| `mount_point` | `/var/vcap/store/juicefs-mount/mnt` | Mount path, with the `mount` feature |
| `mount_read_only` | `false` | Mount read only |

### Bundled PostgreSQL

These apply unless `external-meta` is on.

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `postgres_ip` | none | Static address of the database, a single IP |
| `postgres_vm_type` | the juicefs VM type | VM type |
| `postgres_disk_type` | the juicefs disk type | Disk type |
| `postgres_port` | `5432` | Listen port |

### Route registrar

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `api_route_prefix` | `s3` | Host prefix of the gateway route under the CF system domain |

### OCFP

With the `ocfp` feature, the network is `net-juicefs`, the VM type is `vm-juicefs`, and the disk type is `disk-juicefs`. The node and database addresses come from the reserved addresses of the first subnet, so `ip` and `postgres_ip` are refused.

## Features

### ocfp

We take the OCFP names for the network, VM type, and disk type, and we take the node, smoke-test, and database addresses from the reserved addresses. The blueprint refuses `ip` and `postgres_ip` here.

### external-meta

We drop the bundled PostgreSQL and take the metadata URL and password from Vault, at the path the `provided` block of `kit.yml` names. The blueprint refuses the bundled database parameters.

### external-s3

We take the object store endpoint, bucket, and keys from Vault in place of the RustFS exodus data. The blueprint refuses `rustfs_env` and `rustfs_vault_prefix`, and the RustFS checks are skipped.

### webdav

We add the `juicefs-webdav` job and a generated user and password, and we point the smoke tests at it. The server uses the API certificate.

### mount

We add the `juicefs-mount` job on the node. The smoke-tests errand runs on its own VM, so it cannot check this mount. We check it with the `status` addon.

### encryption

We generate an RSA key and a passphrase and give them to the volume. We keep both in Vault, and we lose the data if we lose them.

### route-registrar

We register the gateway route with Cloud Foundry through the route registrar and NATS TLS. We do not register a WebDAV route.

### scale-small, scale-medium, scale-large

We set the VM size of the node with these. We pick at most one, and none of them with `ocfp`.

### resolute

We move the deployment to the Ubuntu Resolute stemcell and bpm 1.4.41. The blueprint refuses a different `stemcell_os` with this feature, and refuses `stemcell_os: ubuntu-resolute` without it. The pre-deploy hook checks the merged manifest as well.

## Secrets

| Vault path | Keys | Used for |
|------------|------|----------|
| `gateway` | `root_user`, `root_password` | S3 gateway login |
| `postgres` | `password` | Bundled database, unless `external-meta` |
| `webdav` | `user`, `password` | WebDAV login, with `webdav` |
| `encryption` | `passphrase` | Volume encryption, with `encryption` |
| `encryption/rsa` | the key pair | Volume encryption, with `encryption` |
| `certs/ca` | certificate and key | Kit CA, valid for ten years |
| `certs/api` | certificate and key | API certificate, valid for two years |

## Exodus Data

The kit publishes `ips`, `instances`, `domain`, `volume_name`, `s3_url`, `meta_url`, `meta_password`, `access_key`, `ca`, and `encrypted`. With `webdav` it adds `webdav_url`, and with `mount` it adds `mount_point`.

## Addons

We run addons with `genesis <env> do <addon>`.

### smoke (s)

We run the `smoke-tests` errand against every enabled interface.

### status (t)

We run `juicefs status` on the node and print the volume settings and sessions.

### mc (m)

We set up an `mc` alias for the gateway. The addon passes the password on standard input, so it never shows up on a command line, and it installs the kit CA so that `mc` verifies the certificate.

### dump (d)

We run the launcher's `admin dump` action on the node, with or without the S3 gateway and whether or not the volume is mounted. It writes a gzip-compressed metadata dump under `/var/vcap/data/juicefs-volume/dump/`, with the secret keys masked, and prints the `genesis <env> b scp` command that copies it out. The release must include the launcher's `admin dump` action.

## Operational Tasks

### First Deploy

We deploy RustFS first, then run `genesis <env> add-secrets` and `genesis <env> deploy`. The first start formats the volume, and `genesis <env> do smoke` confirms each interface.

### Rotating the API Certificate

We run `genesis <env> rotate-secrets certs/api` and redeploy. The pre-deploy hook refuses a deploy when the certificate does not name the node address.

### Checking the Deployment

We run `genesis <env> b instances` to see the node and `genesis <env> do status` for the volume.

## Troubleshooting

When `genesis check` says there is no RustFS exodus data, we deploy RustFS under the same environment name, or set `params.rustfs_env`. When the deploy refuses a certificate, we rotate `certs/api`. A development release that needs the `url` and `sha1` override is described in the README.

## Unconfirmed Behavior

We have not yet exercised the following on a live deployment.

- We have not tried FUSE mounts on a real stemcell.

- We have not tried the metadata password against a live PostgreSQL.

- We have not checked bpm hook ordering at first start, or a first format with several starters.

- We have not seen how the mount behaves when the object store is unreachable.

- We do not yet know whether the volume accepts an unencrypted RSA key with a passphrase.

- We have not tried the null `url` and `sha1` override of a development release.

- We have not tried the `resolute` feature.
