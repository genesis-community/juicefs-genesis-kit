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
# The launcher's admin mode has no dump, so the command runs juicefs itself,
# and a dump reads only the metadata, so it needs only the metadata password
# and the trust settings.  Where the gateway runs, its env.sh holds them.
# The cf-volume-service feature drops the gateway, and the volume job
# renders only config.json, so there the command copies them from the
# environment that the launcher gave the volume job's JuiceFS client, which
# is the launcher's child.  It copies nothing else, so no object store key
# or passphrase reaches the dump.  That client runs only while the volume
# job does, and the command stops with a reason when it is down.  Both
# sources are readable by root only, so the command runs under sudo.
# meta_url carries no password, so it may sit on the command line.  The
# dump goes to a root-only directory on the persistent-free data disk, and
# the command prints the path of the file it wrote.
sub _remote_command {
  my ($class, $meta_url, $stamp) = @_;
  (my $quoted = $meta_url) =~ s/'/'\\''/g;
  my $dir  = DUMP_DIR;
  my $file = "$dir/dump-$stamp.json.gz";
  return join(' ',
    'sudo -n bash -c',
    q{'set -e;},
    q{if [ -r /var/vcap/jobs/juicefs-gateway/config/env.sh ]; then . /var/vcap/jobs/juicefs-gateway/config/env.sh; else},
    q{pid=$(cat /var/vcap/sys/run/juicefs-volume/juicefs-volume.pid 2>/dev/null || true); client=;},
    q{if [ -n "$pid" ]; then client=$(pgrep -P "$pid" -x juicefs | head -n 1); fi;},
    q{if [ -z "$client" ]; then echo "the juicefs-volume job is not running, so the metadata settings of its JuiceFS client are unavailable" >&2; exit 3; fi;},
    q{while IFS= read -r -d "" kv; do case "$kv" in META_PASSWORD=*|SSL_CERT_FILE=*|SSL_CERT_DIR=*) export "$kv";; esac; done < /proc/$client/environ;},
    q{fi;},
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
