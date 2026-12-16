package Genesis::Hook::Addon::JuiceFS::Status v0.1.0;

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
    "Run the launcher's `admin status` on the node, which prints the volume's settings and its sessions.\n".
    "The metadata password stays on the node and never reaches a command line.";
}
# }}}

# _remote_command - the command that runs on the node {{{
# The launcher reads the volume job's config.json, which holds the metadata
# URL and password and the object store settings, and it hands them to
# JuiceFS through the environment.  config.json is readable by root only, so
# the command runs under sudo, and nothing secret reaches a command line.
sub _remote_command {
  return 'sudo -n /var/vcap/packages/juicefs-launcher/bin/juicefs-launcher admin '.
    '/var/vcap/jobs/juicefs-volume/config/config.json status';
}
# }}}

# perform - Main hook execution {{{
sub perform {
  my ($self) = @_;
  return 1 if $self->completed;

  my $env = $self->env;

  info("");
  info("Running #C{juicefs-launcher admin status} on #C{juicefs/0}...");
  my ($out, $rc, $err) = $env->bosh->execute(
    { stderr => 0, deployment => $env->deployment_name },
    'ssh', 'juicefs/0', '--results',
    '--command', ref($self)->_remote_command,
  );
  bail("juicefs status failed (exit %s):\n%s", $rc // 'unknown', join("\n", grep {defined} $out, $err))
    if !defined($rc) || $rc != 0;
  info("%s", $out);
  return $self->done(1);
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
