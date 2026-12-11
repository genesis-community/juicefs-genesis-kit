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
    "Run `juicefs status` on the node, which prints the volume's settings and its sessions.\n".
    "The metadata password stays on the node and never reaches a command line.";
}
# }}}

# _remote_command - the command that runs on the node {{{
# The job's env.sh holds the metadata password, readable by root only, so the
# command runs under sudo and sources it there.  meta_url carries no
# password, so it may sit on the command line.
sub _remote_command {
  my ($class, $meta_url) = @_;
  (my $quoted = $meta_url) =~ s/'/'\\''/g;
  return join(' ',
    'sudo -n bash -c',
    q{'. /var/vcap/jobs/juicefs-volume/config/env.sh;},
    q{export HOME=/var/vcap/data/juicefs-volume/home;},
    qq{exec /var/vcap/packages/juicefs/bin/juicefs --no-agent status "\$1"'},
    q{_}, qq{'$quoted'},
  );
}
# }}}

# perform - Main hook execution {{{
sub perform {
  my ($self) = @_;
  return 1 if $self->completed;

  my $env = $self->env;
  my $meta_url = scalar($env->exodus_lookup('meta_url', undef));
  bail(
    "Could not read meta_url from the exodus data of %s.\n".
    "Deploy the environment at least once first.", $env->name
  ) unless $meta_url;

  info("");
  info("Running #C{juicefs status} on #C{juicefs/0}...");
  my ($out, $rc, $err) = $env->bosh->execute(
    { stderr => 0, deployment => $env->deployment_name },
    'ssh', 'juicefs/0', '--results',
    '--command', ref($self)->_remote_command($meta_url),
  );
  bail("juicefs status failed (exit %s):\n%s", $rc // 'unknown', join("\n", grep {defined} $out, $err))
    if !defined($rc) || $rc != 0;
  info("%s", $out);
  return $self->done(1);
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
