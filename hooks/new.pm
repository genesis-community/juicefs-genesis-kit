package Genesis::Hook::New::JuiceFS v0.1.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook);

use Genesis qw/bail/;
use Genesis::UI qw/prompt_for_line prompt_for_list/;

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

	my $file_content = "---\n";
	$file_content .= "kit:\n";
	$file_content .= "  name:    $ENV{GENESIS_KIT_NAME}\n";
	$file_content .= "  version: $ENV{GENESIS_KIT_VERSION}\n";
	$file_content .= "\n";
	$file_content .= $self->env->genesis_config_block;
	$file_content .= "\n";
	$file_content .= "params:\n";

	my $volume = prompt_for_line(
		'Name of the volume (also the S3 bucket name):',
		'volume_name', 'juicefs',
		qr/^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/,
		'must be 3 to 63 lowercase letters, digits, and hyphens, starting and ending with a letter or digit'
	);
	$file_content .= "  volume_name: $volume\n";

	# Under ocfp the subnet reservations supply the addresses, network, VM
	# type, and disk type.
	$file_content .= $self->_standalone_params unless $self->want_feature('ocfp');

	if ($self->want_feature('route-registrar')) {
		my $api_route_prefix = prompt_for_line(
			'Route prefix for the S3 endpoint:',
			'api_route_prefix', 's3',
		);
		$file_content .= "  api_route_prefix: $api_route_prefix\n";
	}

	$self->env->write_manifest($file_content);

	return $self->done();
}
# }}}

# _standalone_params - the node parameters outside ocfp {{{
# The API certificate names the node's static IP address, so we ask for it.
# Without it the certificate names only the domain, and a client that dials
# the address cannot verify the node.
sub _standalone_params {
	my ($self) = @_;

	my $ip = prompt_for_line(
		'Static IP address of the JuiceFS node (clients that dial it need it for TLS):',
		'ip', '',
		qr/^(?:[0-9A-Fa-f:.]+)?$/, 'must be an IPv4 or IPv6 address, or empty'
	);

	my $postgres_ip = '';
	unless ($self->want_feature('external-meta')) {
		$postgres_ip = prompt_for_line(
			'Static IP address of the bundled PostgreSQL (empty to let BOSH choose):',
			'postgres_ip', '',
			qr/^(?:[0-9A-Fa-f:.]+)?$/, 'must be an IPv4 or IPv6 address, or empty'
		);
	}

	my $network   = prompt_for_line('Network name for JuiceFS instances:', 'network', 'juicefs');
	my $vm_type   = prompt_for_line('VM type for JuiceFS instances:', 'vm_type', 'default');
	my $disk_type = prompt_for_line('Persistent disk type for the bundled PostgreSQL:', 'disk_type', 'default');

	my $azs = prompt_for_list('line', 'Availability zones', 'az', 1, undef);
	my @azs = @$azs ? @$azs : qw/z1 z2 z3/;

	my $content = '';
	$content .= "  ip:                $ip\n"          if $ip ne '';
	$content .= "  postgres_ip:       $postgres_ip\n" if $postgres_ip ne '';
	$content .= "  juicefs_network:   $network\n";
	$content .= "  juicefs_vm_type:   $vm_type\n";
	$content .= "  juicefs_disk_type: $disk_type\n";
	$content .= "  availability_zones:\n";
	$content .= "  - $_\n" for @azs;
	return $content;
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
