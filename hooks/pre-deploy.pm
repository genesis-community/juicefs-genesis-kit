package Genesis::Hook::PreDeploy::JuiceFS v0.2.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook);

use Genesis qw/bail info warning run load_json new_enough semver/;
use JSON::PP;
use Socket qw/inet_pton AF_INET AF_INET6/;

# bpm releases older than this do not compile on the resolute stemcell,
# because their tini package needs an older CMake than resolute ships.
my $RESOLUTE_MIN_BPM = '1.4.41';

# bpm 1.4.31 cannot start any process on a cgroup v2 stemcell, which noble
# is.  "latest" or no version at all lets the director pick it.
my %NOBLE_BAD_BPM = ('1.4.31' => 1);

# init - Initialize the hook {{{
sub init {
  my ($class, %ops) = @_;
  my $obj = $class->SUPER::init(%ops);
  $obj->check_minimum_genesis_version('3.1.0');
  return $obj;
}
# }}}

# perform - Main hook execution {{{
sub perform {
  my ($self) = @_;

  my $env  = $self->env;
  my $name = $env->name;

  my $manifest = $self->_manifest;
  if ($self->want_feature('resolute')) {
    $self->_check_resolute($manifest);
  } else {
    $self->_check_noble_bpm($manifest);
  }
  $self->_check_postgres_major($manifest);
  $self->_check_object_store;
  $self->_check_api_cert($manifest);

  info("");
  info("#M{$name} - JuiceFS pre-deploy");
  info("  target:     #C{%s}", $name);
  info("  deployment: #C{%s}", $env->deployment_name);
  info("");
  info("Genesis manages credentials - no pre-deploy credential checks needed.");
  info("");

  return $self->done(1);
}
# }}}

# _manifest - the merged manifest that Genesis is about to deploy {{{
# The pre-deploy checks read the merged manifest, because it is the last
# word on what BOSH deploys.
sub _manifest {
  my ($self) = @_;

  my $file = $ENV{GENESIS_MANIFEST_FILE};
  bail(
    "Genesis did not pass the manifest to the JuiceFS pre-deploy hook, so " .
    "its stemcells and releases cannot be checked."
  ) unless defined($file) && -f $file && -r $file;

  # The manifest holds secrets, so its conversion is redacted from the
  # trace log.
  my ($out, $rc, $err) = run({stderr => 0, redact_output => 1}, 'spruce json < "$1"', $file);
  my $manifest = $rc == 0 ? eval {load_json($out)} : undef;
  bail(
    "The manifest at #C{%s} could not be read for the JuiceFS pre-deploy " .
    "checks: %s",
    $file, ($err // '') =~ s/\s+$//r || "spruce exited $rc"
  ) unless ref($manifest) eq 'HASH';
  return $manifest;
}
# }}}

# _check_resolute - the merged manifest really deploys resolute {{{
# The blueprint gate reads params.stemcell_os only, so an environment file
# or a custom feature fragment can still set its own stemcells or override
# the bpm release.  The merged manifest is the last word, so we check it.
# Every stemcell must be ubuntu-resolute, and bpm must be 1.4.41 or newer.
sub _check_resolute {
  my ($self, $manifest) = @_;
  $manifest //= $self->_manifest;

  my $stemcells = $manifest->{stemcells};
  bail(
    "The #c{resolute} feature is enabled, but the manifest lists no stemcells."
  ) unless ref($stemcells) eq 'ARRAY' && @$stemcells;

  my @wrong = map {
    ref($_) eq 'HASH'
      ? sprintf("%s (#R{%s})", $_->{alias} // '?', $_->{os} // 'no os')
      : '#R{an entry that is not a stemcell}'
  } grep {
    ref($_) ne 'HASH' || ($_->{os} // '') ne 'ubuntu-resolute'
  } @$stemcells;
  bail(
    "The #c{resolute} feature is enabled, but the manifest deploys these " .
    "stemcells on another OS: %s.  Remove the override that sets them.",
    join(', ', @wrong)
  ) if @wrong;

  my @bpm = grep {ref($_) eq 'HASH' && ($_->{name} // '') eq 'bpm'}
    @{ref($manifest->{releases}) eq 'ARRAY' ? $manifest->{releases} : []};
  bail(
    "The #c{resolute} feature is enabled, but the manifest deploys no bpm " .
    "release, and the juicefs-gateway job needs bpm %s or newer on resolute.",
    $RESOLUTE_MIN_BPM
  ) unless @bpm;
  for my $release (@bpm) {
    my $version = $release->{version} // '';
    bail(
      "The manifest deploys bpm #R{%s} on a resolute stemcell, which needs " .
      "bpm %s or newer.  Remove the override that pins bpm, so that the " .
      "#c{resolute} feature can choose it.",
      $version eq '' ? 'without a version' : $version, $RESOLUTE_MIN_BPM
    ) unless $version ne 'latest' && semver($version) && new_enough($version, $RESOLUTE_MIN_BPM);
  }
  return 1;
}
# }}}

# _check_noble_bpm - refuse a bpm that cannot start processes on noble {{{
# The kit pins bpm 1.4.22 for noble, but an environment file can override
# the pin.  bpm 1.4.31 starts no process on a cgroup v2 stemcell, and
# "latest" or a missing version lets the director choose whatever bpm it
# holds, which may be 1.4.31.
sub _check_noble_bpm {
  my ($self, $manifest) = @_;

  my @bpm = grep {ref($_) eq 'HASH' && ($_->{name} // '') eq 'bpm'}
    @{ref($manifest->{releases}) eq 'ARRAY' ? $manifest->{releases} : []};
  for my $release (@bpm) {
    my $version = $release->{version} // '';
    my $why = $version eq ''         ? 'without a version, so the director picks one'
            : $version eq 'latest'   ? 'as latest, so the director picks one'
            : $NOBLE_BAD_BPM{$version} ? "at $version, which cannot start processes on cgroup v2"
            : undef;
    next unless $why;
    bail(
      "The manifest deploys bpm %s.  bpm 1.4.31 starts no process on the " .
      "ubuntu-noble stemcell, so the JuiceFS nodes would never come up.  " .
      "Remove the override that pins bpm, so that the kit's pin applies, or " .
      "pin a version other than 1.4.31.",
      $why
    );
  }
  return 1;
}
# }}}

# _check_postgres_major - the bundled PostgreSQL keeps its major version {{{
# A new major version migrates the data directory in place, and the older
# release then refuses to start on it, so the move cannot be undone.  The kit
# records the major version of each deploy in its exodus data as
# postgres_version, and this check refuses a deploy whose manifest asks for
# another one.  The operator either pins the current version with
# params.postgres_version, or acknowledges the one-way upgrade with
# params.postgres_allow_major_upgrade.  A move to an older version is refused
# whatever the acknowledgement says, because PostgreSQL cannot downgrade.
#
# An environment with no exodus data has no previous deploy, and the
# external-meta feature has no bundled database, so both pass.  An exodus from
# a deploy before the kit recorded the version has no postgres_version, so we
# read the features it recorded.  Without resolute the data is on 16, which
# every earlier kit pinned or defaulted to.  With resolute it is on 16 or 18,
# because the kit pinned 18 but an environment could pin 16 itself.  A target
# of 16 cannot change that data silently, since the postgres job refuses to
# start on newer data, so only a target of 18 needs the acknowledgement.  The
# deploy then records the version, and later deploys need nothing.
sub _check_postgres_major {
  my ($self, $manifest) = @_;
  return 1 if $self->want_feature('external-meta');
  $manifest //= $self->_manifest;

  my @groups = grep {ref($_) eq 'HASH' && ($_->{name} // '') eq 'postgres'}
    @{ref($manifest->{instance_groups}) eq 'ARRAY' ? $manifest->{instance_groups} : []};
  my @jobs = grep {ref($_) eq 'HASH' && ($_->{name} // '') eq 'postgres'}
    map {@{ref($_->{jobs}) eq 'ARRAY' ? $_->{jobs} : []}} @groups;
  return 1 unless @jobs;
  my $target = ref($jobs[0]{properties}) eq 'HASH' && ref($jobs[0]{properties}{databases}) eq 'HASH'
    ? $jobs[0]{properties}{databases}{version} : undef;
  return 1 unless defined($target);
  bail(
    "The bundled PostgreSQL asks for major version #R{%s}, which is not a " .
    "whole number.  Set #c{params.postgres_version} to a number such as 16.",
    ref($target) ? 'a structure' : $target
  ) if ref($target) || $target !~ /^[0-9]+$/;

  my $exodus = eval {scalar($self->env->exodus_lookup('.', undef))};
  return 1 unless ref($exodus) eq 'HASH';

  my $previous = $exodus->{postgres_version};
  my $legacy = !(defined($previous) && !ref($previous) && $previous =~ /^[0-9]+$/);
  my $ambiguous = 0;
  if ($legacy) {
    my %features = map {$_ => 1} grep {$_ ne ''} split(/[\s,]+/, ref($exodus->{features}) ? '' : ($exodus->{features} // ''));
    return 1 if $features{'external-meta'};
    $previous = 16;
    $ambiguous = $features{resolute} ? 1 : 0;
  }
  my $name = $self->env->name;

  if ($ambiguous) {
    return 1 if $target <= 16 || $self->_postgres_upgrade_acknowledged;
    bail(
      "The last deploy of #C{%s} did not record the PostgreSQL major version, " .
      "and it used the #c{resolute} feature, so the bundled data is on 16 or " .
      "18.  This deploy asks for #R{%s}, and if the data is on 16, the deploy " .
      "would migrate it to %s, which cannot be undone.  If the data is on 16, " .
      "pin it with #c{params.postgres_version: 16}.  If the data is already " .
      "on %s, or the upgrade is intended after a metadata dump and a database " .
      "backup, set #c{params.postgres_allow_major_upgrade: true} for this " .
      "deploy.  The deploy then records the version, and the setting can go.",
      $name, $target, $target, $target
    );
  }

  return 1 if $target == $previous;

  if ($target < $previous) {
    bail(
      "The bundled PostgreSQL of #C{%s} is on major version #G{%s}, and this " .
      "deploy asks for #R{%s}.  PostgreSQL cannot downgrade a data directory, " .
      "so the postgres job would refuse to start.  Set " .
      "#c{params.postgres_version: %s}, or remove the override that asks for %s.",
      $name, $previous, $target, $previous, $target
    );
  }

  return 1 if $self->_postgres_upgrade_acknowledged;
  bail(
    "The bundled PostgreSQL of #C{%s} is on major version #G{%s}%s, and this " .
    "deploy asks for #R{%s}.  The move migrates the data directory in place " .
    "and cannot be undone, because the older release then refuses to start.  " .
    "To stay on %s, set #c{params.postgres_version: %s}.  To take the " .
    "one-way upgrade, take a metadata dump and a database backup, and set " .
    "#c{params.postgres_allow_major_upgrade: true} for this deploy.  The " .
    "deploy then records the new version, and the setting can go.",
    $name, $previous,
    $legacy ? ", because the last deploy did not record the version and used no #c{resolute} feature" : '',
    $target, $previous, $previous
  );
}
# }}}

# _postgres_upgrade_acknowledged - params.postgres_allow_major_upgrade is true {{{
sub _postgres_upgrade_acknowledged {
  my ($self) = @_;
  my $value = scalar($self->env->lookup('params.postgres_allow_major_upgrade', undef));
  return 0 unless defined($value);
  # A YAML boolean comes back from the lookup as a JSON boolean object.
  return ($value ? 1 : 0) if JSON::PP::is_bool($value);
  return 0 if ref($value);
  return $value =~ /^(?:1|true|yes)$/i ? 1 : 0;
}
# }}}

# _check_object_store - the RustFS deployment this environment reads {{{
# Without the external-s3 feature, the manifest reads the object store from
# the exodus data of the RustFS deployment of the same environment, and the
# secret key from its Vault path.  A deploy without them would fail inside
# the merge with a spruce error, so we stop here with a plain message.  Only
# the presence of the secret key is checked, never its value.
sub _check_object_store {
  my ($self) = @_;
  return 1 if $self->want_feature('external-s3');
  my $env = $self->env;

  my $rustfs_env = scalar($env->lookup('params.rustfs_env', $env->name));
  my $exodus = eval {scalar($env->exodus_lookup('.', undef, "$rustfs_env/rustfs"))};
  bail(
    "The JuiceFS volume needs the RustFS deployment of #C{%s}, but there " .
    "is no RustFS exodus data under #C{%s/rustfs}.  Deploy RustFS first, or " .
    "use the #c{external-s3} feature to point at another object store.",
    $rustfs_env, $rustfs_env
  ) unless ref($exodus) eq 'HASH';

  my @missing = grep {!$exodus->{$_}} qw/s3_api_url access_key ca/;
  bail(
    "The RustFS exodus data of #C{%s} lacks %s.  Redeploy RustFS so that it " .
    "publishes them.", $rustfs_env, join(', ', @missing)
  ) if @missing;

  my $base = $self->_rustfs_secrets_base($rustfs_env);
  my $secret = eval {$env->vault->get($base . 'credentials', 'secret_key')};
  bail(
    "The RustFS secret key is missing at #C{%scredentials:secret_key}.  Run " .
    "#G{genesis %s add-secrets} for the RustFS environment, or set " .
    "#c{params.rustfs_vault_prefix} to where it keeps its secrets.",
    $base, $rustfs_env
  ) unless defined($secret) && $secret ne '';

  info("  #g{[ok]} the RustFS deployment of %s supplies the object store", $rustfs_env);
  return 1;
}
# }}}

# _rustfs_secrets_base - where the RustFS deployment keeps its secrets {{{
sub _rustfs_secrets_base {
  my ($self, $rustfs_env) = @_;
  my $base = scalar($self->env->lookup('params.rustfs_vault_prefix', undef));
  unless (defined($base)) {
    ($base = $rustfs_env) =~ s|-|/|g;
    $base .= '/rustfs';
  }
  $base =~ s#^/?(.*?)/?$#$1#;
  return $self->env->secrets_mount . $base . '/';
}
# }}}

# _check_api_cert - the API certificate names the node address {{{
# The node's address is in meta.api_cert_ip when params.ip or the ocfp
# reservation supplies it.  `genesis add-secrets` does not touch a
# certificate that already exists, so a certificate made before the address
# changed still carries the old one, and a client that dials the new address
# cannot verify it.  We refuse, because the fix is a rotation.  Only the
# public certificate is read, never the key.
sub _check_api_cert {
  my ($self, $manifest) = @_;
  my $env = $self->env;

  # meta is pruned from the manifest that Genesis hands the hook, so the
  # address comes from the unpruned base manifest.
  my $want = eval {scalar($env->manifest_lookup('meta.api_cert_ip', undef))};
  $want = ref($manifest) eq 'HASH' && ref($manifest->{meta}) eq 'HASH'
    ? $manifest->{meta}{api_cert_ip} : undef
    unless defined($want);
  return 1 unless defined($want) && !ref($want) && $want ne '';

  my $path = $env->secrets_base . 'certs/api';
  my $cert = $env->vault->get($path, 'certificate');
  bail(
    "The JuiceFS API certificate at #C{%s} could not be read.  Run " .
    "#G{genesis %s add-secrets} to generate it.",
    $path, $env->name
  ) unless defined($cert) && $cert =~ /BEGIN CERTIFICATE/;

  my %have = map {$_ => 1} _cert_ip_names($cert);
  bail(
    "The JuiceFS API certificate at #C{%s} could not be parsed to check the " .
    "addresses it names.", $path
  ) unless %have;

  my $packed = _packed_ip($want);
  bail(
    "The JuiceFS API certificate does not name the node address %s.  Clients " .
    "verify the certificate by that address.  Run " .
    "#G{genesis %s rotate-secrets certs/api} to renew it, then deploy again.",
    $want, $env->name
  ) unless defined($packed) && $have{$packed};

  info("  #g{[ok]} the API certificate names the node address %s", $want);
  return 1;
}
# }}}

# _cert_ip_names - the IP subject alternative names of a certificate {{{
# Returns each address in packed form, so that IPv6 spellings compare
# equal.  The certificate is public, so it may sit on the command line.
sub _cert_ip_names {
  my ($cert) = @_;
  my ($out, $rc) = run(
    {stderr => '/dev/null'},
    'printf "%s\n" "$1" | openssl x509 -noout -text', $cert
  );
  return () unless $rc == 0 && defined($out);
  my ($san) = $out =~ /X509v3 Subject Alternative Name:[^\n]*\n\s*([^\n]*)/;
  return () unless defined($san);
  return grep {defined} map {_packed_ip($_)} ($san =~ /IP Address:\s*([0-9A-Fa-f:.]+)/g);
}
# }}}

# _packed_ip - an address in packed form, or undef {{{
sub _packed_ip {
  my ($ip) = @_;
  return undef unless defined($ip) && !ref($ip);
  my $p = inet_pton(AF_INET, $ip);
  return "4$p" if defined($p);
  $p = $ip =~ /:/ ? inet_pton(AF_INET6, $ip) : undef;
  return defined($p) ? "6$p" : undef;
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
