package Genesis::Hook::Features::JuiceFS v0.1.0;

use v5.20;
use warnings; # Genesis min perl version is 5.20

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook::Features);

use Genesis qw/bail/;

# init - Initialize the hook {{{
sub init {
	my $class = shift;
	my $obj = $class->SUPER::init(@_);
	$obj->check_minimum_genesis_version('3.1.0');
	return $obj;
}
# }}}

# perform - add the virtual feature that marks the bundled PostgreSQL {{{
# The kit deploys PostgreSQL as the metadata engine unless the environment
# takes one from Vault with external-meta.  +bundled-meta lets kit.yml
# generate the PostgreSQL password only in the first case, and lets the
# blueprint add the bundled fragments without repeating the test.
sub perform {
	my ($self) = @_;
	return 1 if $self->completed;

	for my $feature (@{$self->{features}}) {
		bail(
			"Cannot specify a virtual feature: please specify $1 without the ".
			"preceding '+' to position it in the feature list."
		) if ($feature =~ /^\+(.*)$/);
		$self->add_feature($feature);
	}

	$self->add_feature('+bundled-meta') unless $self->has_feature('external-meta');

	$self->done([$self->build_features_list(
		virtual_features => [ 'bundled-meta' ]
	)]);

	return 1;
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
