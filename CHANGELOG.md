# Changelog

## Unreleased

### Added

- We added the initial JuiceFS kit. It deploys the JuiceFS release as one `juicefs` instance with the `juicefs-volume` and `juicefs-gateway` jobs, and a `smoke-tests` errand.

- We default the object store to the RustFS deployment of the same environment. The manifest reads `s3_api_url`, `ca`, and `access_key` from the RustFS exodus data and the secret key from Vault, and `params.rustfs_env` and `params.rustfs_vault_prefix` redirect the lookup.

- We made the check and pre-deploy hooks refuse a deploy when RustFS has no exodus data, and say to deploy RustFS first or use `external-s3`.

- We added the features `ocfp`, `external-meta`, `external-s3`, `webdav`, `mount`, `encryption`, `route-registrar`, `scale-small`, `scale-medium`, `scale-large`, and `resolute`.

- We added a virtual `+bundled-meta` feature, which the features hook adds unless `external-meta` is on, and which adds the bundled PostgreSQL and its generated password.

- We made the blueprint refuse more than one scale feature, a scale feature with `ocfp`, `external-s3` with the RustFS parameters, `external-meta` with the bundled PostgreSQL parameters, a node count other than one, and node addresses under `ocfp`.

- We added the addons `smoke`, `status`, `mc`, and `dump`. The `mc` addon passes the gateway password on standard input, and `dump` writes a metadata dump on the node.

- We made the pre-deploy hook check that the API certificate names the node address, and on resolute it checks the merged stemcells and bpm.

- We added Go specs with result fixtures for the base deployment and each feature, and Perl hook tests under `spec/hooks`.
