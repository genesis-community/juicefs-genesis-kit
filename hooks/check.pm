package Genesis::Hook::Check::JuiceFS v0.2.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook::Check);

use Genesis qw/info warning/;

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
	my $ok = 1;

	$ok = 0 unless $self->check_cloud_config;
	$ok = 0 unless $self->check_external_meta;
	$ok = 0 unless $self->check_encryption;
	$ok = 0 unless $self->check_object_store;
	$ok = 0 unless $self->check_route_registrar;
	$ok = 0 unless $self->check_cf_volume_service;

	# Stemcells are left to Genesis core, which checks every stemcell the
	# manifest names on deploy and on `genesis check --stemcells`, and skips
	# them under --no-stemcells.  The kit used to repeat that check here,
	# named only ubuntu-noble, and contacted the director even when the
	# operator had turned stemcell checks off.

	return $self->done($ok);
}
# }}}

# check_cloud_config - The vm type, network, and disk type the manifest uses {{{
sub check_cloud_config {
	my ($self) = @_;
	return 1 unless $ENV{GENESIS_CLOUD_CONFIG};

	$self->start_check('cloud-config');

	# An explicit param always wins, as it does in the manifest.  Without one,
	# the ocfp feature names every entry after the environment and type
	# (manifests/ocfp.yml), and otherwise the manifest defaults apply.
	my %default = (vm_type => 'default', network => 'juicefs', disk_type => 'default');
	if ($self->want_feature('ocfp')) {
		my $cloud = "$ENV{GENESIS_ENVIRONMENT}.$ENV{GENESIS_TYPE}.";
		%default = (
			vm_type   => "${cloud}vm-juicefs",
			network   => "${cloud}net-juicefs",
			disk_type => "${cloud}disk-juicefs",
		);
	}
	my $vm_type   = scalar($self->env->lookup('params.juicefs_vm_type',   $default{vm_type}));
	my $network   = scalar($self->env->lookup('params.juicefs_network',   $default{network}));
	my $disk_type = scalar($self->env->lookup('params.juicefs_disk_type', $default{disk_type}));

	$self->has_entry('cloud-config', 'vm_type',   $vm_type);
	$self->has_entry('cloud-config', 'network',   $network);
	$self->has_entry('cloud-config', 'disk_type', $disk_type);

	# The smoke-tests errand can run on its own vm type.
	my $errand_vm_type = scalar($self->env->lookup('params.errand_vm_type', $vm_type));
	$self->has_entry('cloud-config', 'vm_type', $errand_vm_type)
		if $errand_vm_type ne $vm_type;

	return $self->check_result('cloud-config');
}
# }}}

# check_external_meta - the params of an existing metadata engine {{{
# The release supports PostgreSQL and MySQL only, and it builds the metadata
# address from these params, so a value it would reject at deploy time is
# refused here, with the reason.  Release 0.1.0 kept the whole address in
# Vault at metadata:url.  An environment that still has that key and none of
# the params gets the params that the URL stands for, so the operator can
# copy them into the environment file.  The message never carries a password
# from the URL.
sub check_external_meta {
	my ($self) = @_;
	return 1 unless $self->want_feature('external-meta');

	$self->start_check('external-meta');

	my @required = qw/metadata_type metadata_host metadata_database metadata_user/;
	my %param = map {$_ => scalar($self->env->lookup("params.$_", undef))}
		(@required, qw/metadata_port metadata_options/);
	my $set = sub {defined($param{$_[0]}) && !ref($param{$_[0]}) && $param{$_[0]} ne ''};

	my @errors;
	my @missing = grep {!$set->($_)} @required;
	if (@missing) {
		push @errors, sprintf(
			"the feature takes the engine from the params %s, and the environment file " .
			"lacks %s.  metadata_port and metadata_options are optional, and the " .
			"password stays in Vault at metadata:password",
			join(', ', @required), join(', ', @missing)
		);
		my $old = $self->_release_0_1_metadata_params;
		push @errors, $old if defined($old);
		return $self->check_result('external-meta', 'failed', join('; ', @errors));
	}

	my $type = $param{metadata_type};
	push @errors, "the JuiceFS release supports PostgreSQL and MySQL metadata only, and " .
		"metadata_type is '$type', so set it to postgres or mysql"
		unless $type =~ /^(?:postgres|mysql)$/;
	push @errors, "metadata_host must be a bare host name or address without brackets, " .
		"a scheme, a port, or a path"
		if $param{metadata_host} =~ m{[\[\]/@\s]} || $param{metadata_host} =~ /^[A-Za-z][A-Za-z0-9+.-]*:\/\//;
	push @errors, "metadata_port must be a number from 1 to 65535"
		if $set->('metadata_port') && ($param{metadata_port} !~ /^[0-9]+$/ || $param{metadata_port} < 1 || $param{metadata_port} > 65535);
	for my $name (qw/metadata_database metadata_user/) {
		push @errors, "$name must not contain spaces" if $param{$name} =~ /\s/;
	}
	push @errors, "metadata_user must not contain any of : @ / ( ) for MySQL"
		if $type eq 'mysql' && $param{metadata_user} =~ m{[:@/()]};
	push @errors, "metadata_database must not contain any of ? / # for MySQL"
		if $type eq 'mysql' && $param{metadata_database} =~ m{[?/#]};
	if ($set->('metadata_options')) {
		push @errors, "metadata_options must not carry a password, which belongs in Vault at metadata:password"
			if $param{metadata_options} =~ /(?:^|[&;,\s])password=/i;
		push @errors, "metadata_options must not contain spaces"
			if $param{metadata_options} =~ /\s/;
	}

	return $self->check_result('external-meta', 'failed', join('; ', @errors)) if @errors;
	return $self->check_result('external-meta', 'passed');
}
# }}}

# _release_0_1_metadata_params - the params that a 0.1.0 metadata:url stands for {{{
# Returns a message that names the old key and the params to set, or undef
# when the environment has no such key.  A URL with another engine gets a
# message that says the engine is gone.
sub _release_0_1_metadata_params {
	my ($self) = @_;
	my $url = eval {$self->env->vault->get($self->env->secrets_base . 'metadata', 'url')};
	return undef unless defined($url) && !ref($url) && $url ne '';

	my $intro = "the Vault path " . $self->env->secrets_base . "metadata still holds the metadata URL of " .
		"release 0.1.0 at metadata:url, and this kit no longer reads it";
	my ($scheme) = $url =~ m{^([A-Za-z][A-Za-z0-9+.-]*)://};
	$scheme = lc($scheme // '');
	$scheme = 'postgres' if $scheme eq 'postgresql';

	my ($user, $hostport, $database, $query, $had_password);
	if ($scheme eq 'postgres' && $url =~ m{^[^:]+://(?:([^@/]*)@)?([^/?]*)/([^?]*)(?:\?(.*))?$}) {
		($user, $hostport, $database, $query) = ($1, $2, $3, $4);
	} elsif ($scheme eq 'mysql' && $url =~ m{^mysql://(?:([^@/]*)@)?\(([^)]*)\)/([^?]*)(?:\?(.*))?$}) {
		($user, $hostport, $database, $query) = ($1, $2, $3, $4);
	} else {
		return "$intro.  " . (
			$scheme =~ /^(?:postgres|mysql)$/
				? "The URL is not in a form that the kit can read, so set the params by hand"
				: "The engine is " . ($scheme ne '' ? $scheme : 'not a URL') . ", which the JuiceFS release no longer " .
				  "supports, because it takes PostgreSQL and MySQL only.  Move the volume to one of those, or stay on kit release 0.1.0"
		);
	}

	$had_password = defined($user) && $user =~ s/:.*//s;
	my ($host, $port);
	if ($hostport =~ /^\[([^\]]+)\](?::([0-9]+))?$/) {
		($host, $port) = ($1, $2);
	} elsif ($hostport =~ /^([^:]+)(?::([0-9]+))?$/) {
		($host, $port) = ($1, $2);
	}
	return "$intro.  The URL has no host that the kit can read, so set the params by hand"
		unless defined($host) && $host ne '';

	my @options = grep {$_ !~ /^password=/i} split(/&/, $query // '');
	$database =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge if defined($database);
	$user     =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge if defined($user);

	my @params = ("metadata_type: $scheme", "metadata_host: $host");
	push @params, "metadata_port: " . ($port // ($scheme eq 'mysql' ? 3306 : 5432));
	push @params, "metadata_database: $database" if defined($database) && $database ne '';
	push @params, "metadata_user: $user" if defined($user) && $user ne '';
	push @params, "metadata_options: " . join('&', @options) if @options;
	return "$intro.  Set these params in the environment file: " . join(', ', @params) .
		($had_password ? ".  The URL carried a password, which this message does not print, so keep it only at metadata:password" : '');
}
# }}}

# check_encryption - warn about a key that no passphrase protects {{{
# New environments get a key that the passphrase protects.  An environment
# that formatted its volume under an earlier kit holds an unprotected key,
# and the volume cannot change keys, so this check warns and never fails.
sub check_encryption {
	my ($self) = @_;
	return 1 unless $self->want_feature('encryption');

	$self->start_check('encryption');

	my $vault = eval {$self->env->vault};
	my $key = $vault ? $vault->get($self->env->secrets_base . 'encryption/rsa', 'private') : undef;
	return $self->check_result('encryption', 'passed') unless defined($key) && $key ne '';
	return $self->check_result('encryption', 'passed') if $key =~ /ENCRYPTED/;

	return $self->check_result('encryption', 'warning',
		"the RSA key at encryption/rsa:private is not passphrase-protected, so the passphrase " .
		"adds nothing to it, and anyone who can read it from Vault can decrypt the volume's data. " .
		"The volume was formatted with this key and cannot change it, so we leave it as it is, " .
		"and we keep Vault access to this path narrow"
	);
}
# }}}

# check_object_store - the RustFS deployment this environment reads {{{
# Without the external-s3 feature, the manifest reads the object store from
# the exodus data of the RustFS deployment of the same environment, and the
# secret key from its Vault path.  Both exist only after RustFS deploys, so
# we say so here, and not as a spruce error during the merge.
sub check_object_store {
	my ($self) = @_;
	return 1 if $self->want_feature('external-s3');

	$self->start_check('object-store');

	my $rustfs_env = scalar($self->env->lookup('params.rustfs_env', $self->env->name));
	my $exodus = eval { scalar($self->env->exodus_lookup('.', undef, "$rustfs_env/rustfs")) };
	my @errors;
	if ($@) {
		push @errors, "could not read RustFS exodus data: $@";
	} elsif (ref($exodus) ne 'HASH') {
		push @errors, "no RustFS exodus data under $rustfs_env/rustfs, so deploy RustFS first, " .
			"or use the external-s3 feature";
	} else {
		for my $key (qw/s3_api_url access_key ca/) {
			push @errors, "RustFS exodus missing $key" unless $exodus->{$key};
		}
	}

	return $self->check_result('object-store', 'failed', join('; ', @errors)) if @errors;
	return $self->check_result('object-store', 'passed');
}
# }}}

# check_route_registrar - CF exodus data the route-registrar feature needs {{{
# route-registrar uses NATS mTLS (cert and key), not the older password auth.
sub check_route_registrar {
	my ($self) = @_;
	return 1 unless $self->want_feature('route-registrar');

	$self->start_check('route-registrar');

	# The manifest reads the CF exodus data of the environment with the same
	# name (manifests/route-registrar.yml), so the check reads it from there.
	my @errors;
	my $cf_slug   = $self->env->name . '/cf';
	my $cf_exodus = eval { scalar($self->env->exodus_lookup('.', undef, $cf_slug)) };
	if ($@) {
		push @errors, "could not read CF exodus data: $@";
	} elsif (ref($cf_exodus) ne 'HASH') {
		push @errors, "no CF exodus data under $cf_slug, so deploy CF first";
	} else {
		push @errors, "CF exodus missing system_domain"    unless $cf_exodus->{system_domain};
		push @errors, "CF exodus missing core_network"     unless $cf_exodus->{core_network};
		push @errors, "CF exodus missing nats_client_cert" unless $cf_exodus->{nats_client_cert};
		push @errors, "CF exodus missing nats_client_key"  unless $cf_exodus->{nats_client_key};
	}

	return $self->check_result('route-registrar', 'failed', join('; ', @errors)) if @errors;
	return $self->check_result('route-registrar', 'passed');
}
# }}}

# check_cf_volume_service - CF exodus data the cf-volume-service feature needs {{{
# The manifest reads the CF API, the admin credentials, and the apps domain
# from the exodus data of the CF environment that params.cf_deployment_env
# and params.cf_deployment_type name (manifests/cf-volume-service.yml).
sub check_cf_volume_service {
	my ($self) = @_;
	return 1 unless $self->want_feature('cf-volume-service');

	$self->start_check('cf-volume-service');

	my $cf_env  = scalar($self->env->lookup('params.cf_deployment_env', $self->env->name));
	my $cf_type = scalar($self->env->lookup('params.cf_deployment_type', 'cf'));
	my $cf_slug = "$cf_env/$cf_type";

	my @errors;
	my $cf_exodus = eval { scalar($self->env->exodus_lookup('.', undef, $cf_slug)) };
	if ($@) {
		push @errors, "could not read CF exodus data under $cf_slug: $@";
	} elsif (ref($cf_exodus) ne 'HASH') {
		push @errors, "no CF exodus data under $cf_slug, so deploy CF first";
	} else {
		my @missing = grep {
			!defined($cf_exodus->{$_}) || ref($cf_exodus->{$_}) || $cf_exodus->{$_} eq ''
		} qw/admin_username admin_password system_domain apps_domain/;
		push @errors, sprintf("the CF exodus data under %s is missing %s", $cf_slug, join(', ', @missing))
			if @missing;
	}

	for my $param (qw/cf_volume_uid cf_volume_gid/) {
		my $id = scalar($self->env->lookup("params.$param", undef));
		push @errors, "params.$param must be a number from 1 to 4294967294"
			if defined($id) && (ref($id) || $id !~ /^[0-9]+$/ || $id < 1 || $id > 4294967294);
	}

	return $self->check_result('cf-volume-service', 'failed', join('; ', @errors)) if @errors;
	return $self->check_result('cf-volume-service', 'passed');
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
