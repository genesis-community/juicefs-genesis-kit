package Genesis::Hook::Addon::JuiceFS::Acceptance v0.1.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook::Addon);
use Genesis qw/info bail/;

# init - Initialize the hook {{{
sub init {
  my $class = shift;
  my $obj = $class->SUPER::init(@_);
  $obj->check_minimum_genesis_version('3.1.0');
  return $obj;
}
# }}}

# cmd_details - Short description shown in genesis do --list {{{
sub cmd_details {
  return
    "Run the juicefs-acceptance-tests BOSH errand, which pushes an app to Cloud Foundry,\n".
    "binds a JuiceFS volume to it, and checks that a file survives an app restart.\n".
    "It needs the cf-volume-service feature, and CF with the juicefs-volume-services feature.";
}
# }}}

# perform - Main hook execution {{{
sub perform {
  my ($self) = @_;
  return 1 if $self->completed;

  bail(
    "The acceptance addon runs only with the #c{cf-volume-service} feature, ".
    "which deploys the errand it runs."
  ) unless $self->want_feature('cf-volume-service');

  info("");
  info("Running #C{juicefs-acceptance-tests} errand...");

  # run_errand goes through the environment's BOSH director, and it stops
  # the addon with the errand's output when the errand fails.
  $self->env->bosh->run_errand("juicefs-acceptance-tests");

  info("#g{[ok]} acceptance tests passed");
  return $self->done(1);
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
