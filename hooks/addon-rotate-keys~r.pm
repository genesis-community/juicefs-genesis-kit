package Genesis::Hook::Addon::JuiceFS::RotateKeys v0.2.0;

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
    "Apply the object store keys of the deployed manifest to the filesystem.\n".
    "JuiceFS keeps the keys in the metadata, so a deploy of new keys changes nothing until this runs.\n".
    "Run it after the deploy and before the old keys are revoked.";
}
# }}}

# _remote_command - the command that runs on the node {{{
# The launcher passes the keys from the volume job's config.json to one
# `juicefs config` run.  JuiceFS has no other way to take new keys, so they
# sit on that process's command line for a second or two.  The juicefs node
# runs nothing for anyone else, so no one else can read them there.
sub _remote_command {
  return 'sudo -n /var/vcap/packages/juicefs-launcher/bin/juicefs-launcher admin '.
    '/var/vcap/jobs/juicefs-volume/config/config.json rotate-keys';
}
# }}}

# perform - Main hook execution {{{
sub perform {
  my ($self) = @_;
  return 1 if $self->completed;

  my $env = $self->env;

  info("");
  info("Running #C{juicefs-launcher admin rotate-keys} on #C{juicefs/0}...");
  my ($out, $rc, $err) = $env->bosh->execute(
    { stderr => 0, deployment => $env->deployment_name },
    'ssh', 'juicefs/0', '--results',
    '--command', ref($self)->_remote_command,
  );
  bail("juicefs rotate-keys failed (exit %s):\n%s", $rc // 'unknown', join("\n", grep {defined} $out, $err))
    if !defined($rc) || $rc != 0;
  info("%s", $out);

  info("");
  info("The new keys were on the command line of one process on #C{juicefs/0} for a moment,");
  info("so they were visible in its process list.  Every running mount switches to them");
  info("within about 12 seconds.  Wait at least a minute, and then revoke the old keys");
  info("in the object store.");
  info("");
  return $self->done(1);
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
