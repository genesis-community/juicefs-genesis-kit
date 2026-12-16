package Genesis::Hook::Addon::JuiceFS v0.1.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {
  push @INC,
    $ENV{GENESIS_LIB}
      ? $ENV{GENESIS_LIB}
      : $ENV{HOME}.'/.genesis/lib'
}

use parent qw(Genesis::Hook::Addon);
use Genesis qw/bail/;

# Supported addons:
#   smoke  (s) - run the smoke-tests BOSH errand
#   status (t) - run the launcher's `admin status` on the node
#   mc     (m) - configure an mc alias for the S3 gateway
#   dump   (d) - write a metadata dump on the node
#   rotate-keys (r) - apply the object store keys of the manifest to the volume
#   acceptance (a) - run the juicefs-acceptance-tests errand (cf-volume-service)
my %SHORTCUTS = (
  s => 'smoke',
  t => 'status',
  m => 'mc',
  d => 'dump',
  r => 'rotate-keys',
  a => 'acceptance',
);

# init - enforce a minimum Genesis version {{{
sub init {
  my ($class, %ops) = @_;
  my $self = $class->SUPER::init(%ops);
  $self->check_minimum_genesis_version('3.1.0');
  return $self;
}
# }}}

# valid_addons - return the list of supported addon command names {{{
sub valid_addons {
  return qw/smoke status mc dump rotate-keys acceptance/;
}
# }}}

# addon_name_for - resolve a shortcut letter or full name to canonical addon name {{{
sub addon_name_for {
  my ($self, $cmd) = @_;
  return $SHORTCUTS{$cmd} if exists $SHORTCUTS{$cmd};
  return $cmd;
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
