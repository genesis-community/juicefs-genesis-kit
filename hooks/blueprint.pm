package Genesis::Hook::Blueprint::JuiceFS v0.2.0;

use v5.20;
use warnings; # Genesis min perl version is 5.20

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook::Blueprint);

use Genesis qw/bail info warning error mkfile_or_fail count_nouns run/;
use File::Temp qw/tempdir/;
use Socket qw/inet_pton AF_INET AF_INET6/;

sub init {
	my $class = shift;
	my $obj = $class->SUPER::init(@_);
	$obj->check_minimum_genesis_version('3.1.0');
	return $obj;
}

sub perform {
	my ($self) = @_;
	return 1 if $self->completed;

	$self->_refuse_invalid_combinations;
	$self->_ensure_encryption_key;

	my $bundled_meta = !$self->want_feature('external-meta');
	my $external_s3  = $self->want_feature('external-s3');

	$self->add_files(
		'manifests/juicefs.yml',
		'manifests/releases/juicefs-ocfp.yml',
		'manifests/releases/bpm.yml',
	);
	$self->add_files($external_s3 ? 'manifests/external-s3.yml' : 'manifests/object-store-rustfs.yml');
	if ($bundled_meta) {
		$self->add_files('manifests/bundled-meta.yml', 'manifests/releases/postgres.yml');
	} else {
		$self->add_files('manifests/external-meta.yml');
	}

	my $iaas = $self->iaas;
	$self->add_files('manifests/azure.yml')   if $iaas eq 'azure';
	$self->add_files('manifests/stackit.yml') if $iaas eq 'stackit';

	my $dynamic_network = $self->want_feature('ocfp')
		? $self->_ocfp_network_fragment($bundled_meta)
		: $self->_params_network_fragment($bundled_meta);

	my %added_releases;
	my @invalid = ();
	for my $feature ($self->features) {
		if ($feature eq 'ocfp') {
			$self->add_files('manifests/ocfp.yml');

		} elsif ($feature =~ /^(webdav|mount|encryption)$/) {
			$self->add_files("manifests/${1}.yml");

		} elsif ($feature eq 'route-registrar') {
			$self->add_files('manifests/route-registrar.yml');
			unless ($added_releases{'routing'}++) {
				$self->add_files('manifests/releases/routing.yml');
			}
			unless ($added_releases{'bosh-dns-aliases'}++) {
				$self->add_files('manifests/releases/bosh-dns-aliases.yml');
			}

		} elsif ($feature =~ /^scale-(small|medium|large)$/) {
			$self->add_files("manifests/scale-${1}.yml");

		} elsif ($feature =~ /^(external-s3|external-meta|resolute|cf-volume-service)$/ || $feature =~ /^\+/) {
			# external-s3 and external-meta were handled above, resolute and
			# cf-volume-service are handled after the loop, and the virtual
			# features +bundled-meta and +s3-gateway have no fragment of their
			# own.

		} elsif (-f "$ENV{GENESIS_ROOT}/${feature}.yml") {
			$self->add_files("$ENV{GENESIS_ROOT}/${feature}.yml");

		} else {
			push @invalid, $feature;
		}
	}

	bail(
		"Invalid %s encountered: %s",
		count_nouns(scalar(@invalid), 'feature', suppress_count => 1),
		join(', ', @invalid)
	) if @invalid;

	# The dynamic fragments go after every feature fragment, so the static
	# addresses win over a fragment that sets its own.
	unless ($external_s3) {
		my $base = $self->rustfs_secrets_base;
		my $file = 'manifests/object-store.dynamic.yml';
		mkfile_or_fail(
			$self->env->kit->path($file), 0644,
			"meta:\n  rustfs:\n    secrets_base: \"$base\"\n"
		);
		$self->add_files($file);
	}

	unless ($bundled_meta) {
		my $fragment = $self->_external_meta_fragment;
		if ($fragment) {
			my $file = 'manifests/metadata.dynamic.yml';
			mkfile_or_fail($self->env->kit->path($file), 0644, $fragment);
			$self->add_files($file);
		}
	}

	if ($dynamic_network) {
		my $file = 'manifests/network.dynamic.yml';
		mkfile_or_fail($self->env->kit->path($file), 0644, $dynamic_network);
		$self->add_files($file);
	}

	# cf-volume-service removes the smoke-tests errand, so it goes after the
	# network fragment, which names the errand's address and would otherwise
	# add the errand back.
	$self->add_files('manifests/cf-volume-service.yml') if $self->want_feature('cf-volume-service');

	$self->_process_resolute($bundled_meta);

	return $self->done(1);
}

# _ensure_encryption_key - an RSA key that the passphrase protects {{{
# Genesis can only generate an RSA key with no passphrase, so the kit does not
# declare the encryption key in kit.yml, and this hook creates it before
# Genesis builds its secrets plan.  It writes only when the key is missing, so
# a volume that was formatted with an existing key keeps that key, and the
# check hook warns when that key has no protection.  The passphrase is made
# here too when it is missing, because the key needs it first.
#
# The JuiceFS client reads the traditional PEM format, with its Proc-Type
# header, and not the PKCS#8 format that newer OpenSSL writes by default.
# Neither the key nor the passphrase reaches a command line.  openssl takes
# the passphrase from the environment, and the safe commands name files in a
# private temporary directory, which is removed at the end.
sub _ensure_encryption_key {
	my ($self) = @_;
	return 1 unless $self->want_feature('encryption');

	my $vault = eval {$self->env->vault};
	return 1 unless $vault;
	my $base = $self->env->secrets_base;
	return 1 if $vault->has("${base}encryption/rsa", 'private');

	my $dir = tempdir('juicefs-key-XXXXXX', TMPDIR => 1, CLEANUP => 1);
	chmod 0700, $dir;

	my $passphrase = $vault->has("${base}encryption", 'passphrase')
		? $vault->get("${base}encryption", 'passphrase')
		: undef;
	my $fresh = !defined($passphrase) || $passphrase eq '';
	$passphrase = _random_alphanumeric(48) if $fresh;

	my $env = sub {+{env => {JUICEFS_KEY_PASSPHRASE => $passphrase}, redact_env => 1, stderr => 0}};
	my $key = "$dir/key";
	my $pub = "$dir/pub";
	my ($out, $rc) = run($env->(), 'openssl genrsa -aes256 -traditional -passout env:JUICEFS_KEY_PASSPHRASE -out "$1" 4096', $key);
	($out, $rc) = run($env->(), 'openssl genrsa -aes256 -passout env:JUICEFS_KEY_PASSPHRASE -out "$1" 4096', $key) if $rc;
	bail("Could not generate the encryption key with openssl.") if $rc || !-s $key;

	my $pem = _slurp($key);
	bail(
		"openssl wrote the encryption key in a format that the JuiceFS client cannot read. " .
		"It needs the traditional PEM format with a Proc-Type header."
	) unless $pem =~ /Proc-Type: 4,ENCRYPTED/;

	($out, $rc) = run($env->(), 'openssl rsa -passin env:JUICEFS_KEY_PASSPHRASE -in "$1" -pubout -out "$2"', $key, $pub);
	bail("Could not derive the public encryption key with openssl.") if $rc || !-s $pub;

	my @pairs;
	if ($fresh) {
		my $file = "$dir/passphrase";
		_write_private($file, $passphrase);
		my ($sout, $src) = $vault->query({redact_output => 1}, 'set', "${base}encryption", "passphrase\@$file");
		bail("Could not store the encryption passphrase in Vault.") if $src;
	}
	my ($sout, $src) = $vault->query({redact_output => 1}, 'set', "${base}encryption/rsa", "private\@$key", "public\@$pub");
	bail("Could not store the encryption key in Vault.") if $src;

	info("#G{[ok]} created a passphrase-protected RSA key for the volume at #C{%sencryption/rsa}", $base);
	return 1;
}

sub _random_alphanumeric {
	my ($length) = @_;
	my @chars = ('a'..'z', 'A'..'Z', 0..9);
	open(my $fh, '<:raw', '/dev/urandom') or bail("Could not read /dev/urandom for the passphrase.");
	my $text = '';
	while (length($text) < $length) {
		read($fh, my $byte, 1) or bail("Could not read /dev/urandom for the passphrase.");
		my $n = ord($byte);
		next if $n >= 248; # 248 is the largest multiple of 62 below 256, so no character is favored
		$text .= $chars[$n % 62];
	}
	close $fh;
	return $text;
}

sub _slurp {
	my ($file) = @_;
	open(my $fh, '<', $file) or bail("Could not read %s: %s", $file, $!);
	local $/;
	my $text = <$fh>;
	close $fh;
	return $text;
}

sub _write_private {
	my ($file, $text) = @_;
	my $old = umask(0077);
	open(my $fh, '>', $file) or bail("Could not write %s: %s", $file, $!);
	print $fh $text;
	close $fh;
	umask($old);
}
# }}}

# rustfs_secrets_base - the Vault path of the RustFS deployment's secrets {{{
# RustFS keeps its secret key only in Vault, at credentials:secret_key under
# its own secrets base.  That base is the secrets mount, the environment
# name with its dashes turned into slashes, and the kit type, unless
# params.rustfs_vault_prefix names it.
sub rustfs_secrets_base {
	my ($self) = @_;
	my $base = scalar($self->env->lookup('params.rustfs_vault_prefix', undef));
	unless (defined($base)) {
		my $env_name = scalar($self->env->lookup('params.rustfs_env', $self->env->name));
		($base = $env_name) =~ s|-|/|g;
		$base .= '/rustfs';
	}
	$base =~ s#^/?(.*?)/?$#$1#;
	return $self->env->secrets_mount . $base . '/';
}
# }}}

# _refuse_invalid_combinations - refuse feature and param combinations that cannot work {{{
sub _refuse_invalid_combinations {
	my ($self) = @_;

	my @scales = grep {/^scale-/} $self->features;
	bail(
		"The features %s each set the VM size.  Choose one of #c{scale-small}, " .
		"#c{scale-medium}, or #c{scale-large}.", join(', ', map {"#c{$_}"} @scales)
	) if @scales > 1;

	bail(
		"The #c{%s} feature sets the VM and disk types, and the #c{ocfp} feature " .
		"sets them from the ocfp cloud config.  Remove #c{%s}, or remove #c{ocfp}.",
		$scales[0], $scales[0]
	) if @scales && $self->want_feature('ocfp');

	bail(
		"The #c{external-s3} feature takes the object store from Vault, so it ignores " .
		"#c{params.rustfs_env} and #c{params.rustfs_vault_prefix}.  Remove them, or " .
		"remove #c{external-s3} to use the RustFS deployment."
	) if $self->want_feature('external-s3') && grep {
		defined(scalar($self->env->lookup("params.$_", undef)))
	} qw/rustfs_env rustfs_vault_prefix/;

	bail(
		"The #c{external-meta} feature drops the bundled PostgreSQL, so it ignores " .
		"#c{params.postgres_ip}, #c{params.postgres_vm_type}, " .
		"#c{params.postgres_disk_type}, #c{params.postgres_version}, and " .
		"#c{params.postgres_allow_major_upgrade}.  Remove them, or remove #c{external-meta}."
	) if $self->want_feature('external-meta') && grep {
		defined(scalar($self->env->lookup("params.$_", undef)))
	} qw/postgres_ip postgres_vm_type postgres_disk_type postgres_version postgres_allow_major_upgrade/;

	bail(
		"The #c{mount} feature mounts the volume with the release's juicefs-volume job, " .
		"which has no read-only option, so it ignores #c{params.mount_read_only}.  " .
		"Remove it."
	) if $self->want_feature('mount')
		&& defined(scalar($self->env->lookup('params.mount_read_only', undef)));

	if ($self->want_feature('cf-volume-service')) {
		my @clash = grep {$self->want_feature($_)} qw/webdav route-registrar/;
		bail(
			"The #c{cf-volume-service} feature keeps the application volumes away " .
			"from every client but the Diego cells, so it drops the S3 gateway, " .
			"and so it cannot run with %s.  Serve S3 or WebDAV from a separate " .
			"JuiceFS environment.", join(' or ', @clash)
		) if @clash;
	}

	my $instances = scalar($self->env->lookup('params.instances', undef));
	bail(
		"The JuiceFS kit deploys one node, because only one client of a volume " .
		"may run its background jobs.  Remove #c{params.instances}, or set it to 1."
	) if defined($instances) && (ref($instances) || $instances !~ /^\s*1\s*$/);

	if ($self->want_feature('ocfp')) {
		for my $param (qw/ip postgres_ip/) {
			next unless defined(scalar($self->env->lookup("params.$param", undef)));
			bail(
				"The #c{ocfp} feature takes the node addresses from the ocfp " .
				"#c{juicefs_ip} and #c{juicefs_ip_postgres} reservations, so it " .
				"ignores #c{params.%s}.  Remove it.", $param
			);
		}
	}
	return;
}
# }}}

# _ocfp_network_fragment - addresses and AZs from the ocfp reservations {{{
sub _ocfp_network_fragment {
	my ($self, $bundled_meta) = @_;

	my $subnets = $self->env->ocfp_config_lookup('net.subnets');
	my $prefix  = $self->env->ocfp_subnet_prefix;
	my $az_map  = $self->env->director_exodus_lookup('/network')->{azs};

	my ($ip, $smoke_ip, $postgres_ip, $az);
	for my $subnet (sort grep {/^$prefix/} keys %$subnets) {
		my $reserved = $subnets->{$subnet}{'reserved-ips'} || {};
		next unless $reserved->{juicefs_ip};
		$ip          = $reserved->{juicefs_ip};
		$smoke_ip    = $reserved->{juicefs_ip_smoke};
		$postgres_ip = $reserved->{juicefs_ip_postgres};
		my $az_key   = $subnets->{$subnet}{az};
		if (!$az_key) {
			warning("No AZ found for subnet %s", $subnet);
		} else {
			$az = $az_map->{$az_key}{name};
		}
		last;
	}

	bail("No ocfp subnet reserves a #c{juicefs_ip} address, so there is nowhere to put the JuiceFS node.")
		unless $ip;
	bail("No valid availability zone found for the JuiceFS node") unless $az;
	bail(
		"The ocfp subnet reserves #c{juicefs_ip} but not #c{juicefs_ip_postgres}, " .
		"so the bundled PostgreSQL has no address.  Reserve it, or use #c{external-meta}."
	) if $bundled_meta && !$postgres_ip;

	my $network_name = "$ENV{GENESIS_ENVIRONMENT}.$ENV{GENESIS_TYPE}.net-juicefs";
	my $cpi_name = $self->env->cpi_name;
	my $az_block = "\n- name: $az" . (defined $cpi_name ? "\n  cpi: $cpi_name" : '');

	my $fragment = "azs:$az_block\n\ninstance_groups:\n"
		. "- name: juicefs\n  azs:\n  - $az\n  instances: 1\n  networks:\n  - (( replace ))\n"
		. "  - name: $network_name\n    static_ips:\n    - $ip\n";
	# The errand gets its own reserved address, so it never competes for a
	# dynamic one.  The base entry's network name is an unresolved grab at
	# merge time, so the replace keeps spruce from appending a second entry.
	$fragment .= "- name: smoke-tests\n  networks:\n  - (( replace ))\n"
		. "  - name: $network_name\n    static_ips:\n    - $smoke_ip\n" if $smoke_ip;
	$fragment .= "- name: postgres\n  networks:\n  - (( replace ))\n"
		. "  - name: $network_name\n    static_ips:\n    - $postgres_ip\n" if $bundled_meta;

	return $fragment . $self->_address_fragment($ip, $bundled_meta ? $postgres_ip : undef);
}
# }}}

# _params_network_fragment - addresses from params.ip and params.postgres_ip {{{
# Both are optional.  Without params.ip, BOSH picks the node's address from
# the cloud config range at deploy time.  Genesis generates the API
# certificate before that, so the certificate names the domain and not the
# address, and a client has to dial the domain.
sub _params_network_fragment {
	my ($self, $bundled_meta) = @_;

	my $ip  = scalar($self->env->lookup('params.ip', undef));
	my $pip = scalar($self->env->lookup('params.postgres_ip', undef));
	return '' unless defined($ip) || defined($pip);

	bail("#c{params.ip} must be a single IP address, not a list or a range.")
		if defined($ip) && !_is_ip_address($ip);
	bail("#c{params.postgres_ip} must be a single IP address, not a list or a range.")
		if defined($pip) && !_is_ip_address($pip);

	my $fragment = "instance_groups:\n";
	$fragment .= "- name: juicefs\n  networks:\n"
		. "  - name: (( grab params.juicefs_network || \"juicefs\" ))\n    static_ips:\n    - $ip\n"
		if defined($ip);
	# The bundled fragment already names the network with another expression,
	# and spruce does not merge two unresolved expressions into one entry, so
	# the entry replaces the list, as the ocfp fragment does.
	$fragment .= "- name: postgres\n  networks:\n  - (( replace ))\n"
		. "  - name: (( grab params.juicefs_network || \"juicefs\" ))\n    static_ips:\n    - $pip\n"
		if defined($pip);
	return $fragment . $self->_address_fragment($ip, $pip);
}
# }}}

# _address_fragment - the API certificate address and the URL hosts {{{
# kit.yml names the API certificate after meta.api_cert_ip, a single slot,
# because Genesis dereferences kit metadata as scalars and builds the
# certificate names without downloading the cloud config.  meta.url_host and
# meta.postgres_host are the addresses as they sit in a URL, so an IPv6
# address gets brackets.
sub _address_fragment {
	my ($self, $ip, $postgres_ip) = @_;
	my $host = sub { $_[0] =~ /:/ ? "[$_[0]]" : $_[0] };
	my $fragment = '';
	$fragment .= "\nexodus:\n  ips: $ip\n" if defined($ip);
	$fragment .= "\nmeta:\n";
	$fragment .= "  api_cert_ip: \"$ip\"\n  url_host: \"" . $host->($ip) . "\"\n" if defined($ip);
	$fragment .= "  postgres_host: \"" . $host->($postgres_ip) . "\"\n" if defined($postgres_ip);
	return $fragment;
}
# }}}

# _external_meta_fragment - the port and address of an external metadata engine {{{
# The release takes the engine as a structured hash, and the exodus data
# publishes the same address as a URL with no password.  The URL form depends
# on the engine, and an IPv6 host needs brackets in it, so the hook builds it
# and manifests/external-meta.yml grabs it.  The release builds its own URL
# from the hash, and it brackets an IPv6 host itself, so the hash keeps the
# bare host.  The check hook reports a missing or malformed value, so this
# builds nothing until the engine, the host, the user, and the database are
# all present, and it refuses an engine that the release does not support.
sub _external_meta_fragment {
	my ($self) = @_;
	my $param = sub { scalar($self->env->lookup("params.$_[0]", undef)) };

	my $type = $param->('metadata_type');
	return '' unless defined($type);
	bail(
		"The JuiceFS release supports PostgreSQL and MySQL metadata only, and " .
		"#c{params.metadata_type} is #R{%s}.  Set it to #c{postgres} or #c{mysql}.",
		ref($type) ? 'not a string' : $type
	) if ref($type) || $type !~ /^(?:postgres|mysql)$/;

	my ($host, $user, $database) = map {$param->($_)} qw/metadata_host metadata_user metadata_database/;
	return '' if grep {!defined($_) || ref($_) || $_ eq ''} ($host, $user, $database);

	my $port = $param->('metadata_port');
	$port = $type eq 'mysql' ? 3306 : 5432 unless defined($port);
	return '' if ref($port) || $port !~ /^[0-9]+$/;

	my $options = $param->('metadata_options');
	$options = '' unless defined($options) && !ref($options);

	my $escape = sub {(my $v = $_[0]) =~ s/([^A-Za-z0-9._~-])/sprintf('%%%02X', ord($1))/ge; $v};
	my $url_host = $host =~ /:/ && $host !~ /^\[/ ? "[$host]" : $host;
	my $url = $type eq 'mysql'
		? sprintf('mysql://%s:@(%s:%s)/%s', $user, $url_host, $port, $database)
		: sprintf('postgres://%s@%s:%s/%s', $escape->($user), $url_host, $port, $escape->($database));
	$url .= "?$options" if $options ne '';

	(my $quoted = $url) =~ s/(["\\])/\\$1/g;
	return "meta:\n  metadata_port: $port\n  metadata_url: \"$quoted\"\n";
}
# }}}

# _is_ip_address - true for a single IPv4 or IPv6 address {{{
sub _is_ip_address {
	my ($ip) = @_;
	return 0 unless defined($ip) && !ref($ip) && $ip ne '';
	return 1 if defined(inet_pton(AF_INET, $ip));
	return 1 if $ip =~ /:/ && defined(inet_pton(AF_INET6, $ip));
	return 0;
}
# }}}

# _process_resolute - Opt-in ubuntu-resolute stemcell support {{{
sub _process_resolute {
	my ($self, $bundled_meta) = @_;

	if ($self->want_feature('resolute')) {
		my $stemcell_os = scalar($self->env->lookup('params.stemcell_os', 'ubuntu-resolute'));
		bail(
			"The #c{resolute} feature sets the stemcell os to ubuntu-resolute, but " .
			"the environment sets #c{params.stemcell_os} to #R{%s}.  " .
			"Remove that parameter.", $stemcell_os
		) if $stemcell_os ne 'ubuntu-resolute';
		$self->add_files(
			'manifests/resolute.yml',
			# bpm releases older than 1.4.41 do not compile on resolute.
			'manifests/releases/bpm-resolute.yml',
		);
		# postgres-release 52 does not compile on resolute.
		$self->add_files('manifests/releases/postgres-resolute.yml') if $bundled_meta;
	} elsif (scalar($self->env->lookup('params.stemcell_os', 'ubuntu-noble')) eq 'ubuntu-resolute') {
		bail(
			"The environment sets #c{params.stemcell_os} to ubuntu-resolute " .
			"without the #c{resolute} feature.  Enable the feature and remove " .
			"that parameter."
		);
	}
	return;
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
