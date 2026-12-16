package Genesis::Hook::Info::JuiceFS v0.2.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook);

use Genesis qw/bail info/;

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

	my $exodus = $self->env->exodus_lookup('.', {});
	my $unset  = '(not set)';

	my $vault_path = $self->env->secrets_base;

	info("JuiceFS Info:");
	info("  Volume:         %s", $exodus->{volume_name} || $unset);
	unless ($self->want_feature('cf-volume-service')) {
		info("  S3 gateway URL: %s", $exodus->{s3_url}     || $unset);
		info("  WebDAV URL:     %s", $exodus->{webdav_url} || 'not enabled');
	}
	info("  Mount point:    %s", $exodus->{mount_point} || '/var/vcap/data/juicefs-volume/mount');
	info("  Metadata URL:   %s", $exodus->{meta_url}   || $unset);
	info("  Encrypted:      %s", ($exodus->{encrypted} && $exodus->{encrypted} ne 'false') ? 'yes' : 'no');
	if ($self->want_feature('cf-volume-service')) {
		# The cf kit's juicefs-volume-services feature reads these from the
		# exodus data, and the cells squash every app user to the pair.
		info("  CF broker:      %s", $exodus->{cf_volume_service_broker_name} || $unset);
		info("  Shared link:    %s from deployment %s",
			$exodus->{cf_volume_service_link} || $unset,
			$exodus->{cf_volume_service_deployment} || $unset);
		info("  App uid:gid:    %s", $exodus->{cf_volume_service_all_squash} || $unset);
		info("  Broker secret:  (stored in vault at %sbroker:password)", $vault_path);
	} else {
		info("  Access key:     (stored in vault at %sgateway:root_user)", $vault_path);
		info("  Secret key:     (stored in vault at %sgateway:root_password)", $vault_path);
	}

	return $self->done(1);
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
