package Genesis::Hook::Addon::JuiceFS::Dump v0.1.0;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook::Addon);
use Genesis qw/info bail/;

use constant DUMP_DIR => '/var/vcap/data/juicefs-volume/dump';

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
    "Write a gzip-compressed dump of the volume's metadata on the node.\n".
    "The dump holds the file tree and no file contents.";
}
# }}}

# _remote_command - the command that runs on the node {{{
# The launcher's admin mode has no dump, so the command runs juicefs itself.
# The gateway job's env.sh holds the metadata password as META_PASSWORD, and
# the CA bundle and the encryption passphrase that the volume needs, and
# only root can read it, so the command sources it under sudo.  meta_url
# carries no password, so it may sit on the command line.  The dump goes to
# a root-only directory on the persistent-free data disk, and the command
# prints the path of the file it wrote.
sub _remote_command {
  my ($class, $meta_url, $stamp) = @_;
  (my $quoted = $meta_url) =~ s/'/'\\''/g;
  my $dir  = DUMP_DIR;
  my $file = "$dir/dump-$stamp.json.gz";
  return join(' ',
    'sudo -n bash -c',
    q{'set -e; . /var/vcap/jobs/juicefs-gateway/config/env.sh;},
    qq{install -d -m 0700 $dir $dir/home;},
    qq{export HOME=$dir/home;},
    qq{/var/vcap/packages/juicefs/bin/juicefs --no-agent dump "\$1" $file;},
    qq{echo JUICEFS_DUMP=$file'},
    q{_}, qq{'$quoted'},
  );
}
# }}}

# perform - Main hook execution {{{
sub perform {
  my ($self) = @_;
  return 1 if $self->completed;

  bail(
    "The #c{cf-volume-service} feature drops the S3 gateway, and this addon ".
    "hands the dump out through the gateway.  Use #G{genesis %s do acceptance} instead.",
    $self->env->name
  ) if $self->want_feature('cf-volume-service');

  my $env = $self->env;
  my $meta_url = scalar($env->exodus_lookup('meta_url', undef));
  bail(
    "Could not read meta_url from the exodus data of %s.\n".
    "Deploy the environment at least once first.", $env->name
  ) unless $meta_url;

  my @t = gmtime;
  my $stamp = sprintf('%04d%02d%02dT%02d%02d%02dZ', $t[5] + 1900, $t[4] + 1, @t[3, 2, 1, 0]);

  info("");
  info("Dumping the metadata of #C{%s} on #C{juicefs/0}...", $env->name);
  my ($out, $rc, $err) = $env->bosh->execute(
    { stderr => 0, deployment => $env->deployment_name },
    'ssh', 'juicefs/0', '--results',
    '--command', ref($self)->_remote_command($meta_url, $stamp),
  );
  bail("juicefs dump failed (exit %s):\n%s", $rc // 'unknown', join("\n", grep {defined} $out, $err))
    if !defined($rc) || $rc != 0;
  my ($file) = ($out // '') =~ /JUICEFS_DUMP=(\S+)/;
  bail("juicefs dump printed no file name:\n%s", $out // '') unless defined($file);

  info("");
  info("The dump is at #C{%s} on #C{juicefs/0}.", $file);
  info("Copy it off the node with:");
  info("");
  info("  #G{genesis %s b scp juicefs/0:%s .}", $env->name, $file);
  info("");
  return $self->done(1);
}
# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
