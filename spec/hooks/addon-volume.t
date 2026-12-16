#!/usr/bin/env perl
# Proves that the status and dump addons run the right commands
# on the juicefs node, through the layout of the juicefs-ocfp release.  The
# status and rotate-keys addons go through the launcher's admin mode against
# the volume job's config.json, and so does the dump addon, whether or not
# the gateway runs and whether or not the volume is mounted.  None of them
# may put a secret on a command line or in what it prints.
#
# Each case hands the hook a stub environment whose BOSH object records the
# ssh call.  Run it with `prove spec/hooks` or `perl spec/hooks/addon-volume.t`.

use v5.20;
use warnings;

use Cwd qw/abs_path/;
use File::Basename qw/dirname/;
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

my $hooks = abs_path(dirname(__FILE__).'/../../hooks');
require "$hooks/addon-status~t.pm";
require "$hooks/addon-dump~d.pm";

my %class = (
	status => 'Genesis::Hook::Addon::JuiceFS::Status',
	dump   => 'Genesis::Hook::Addon::JuiceFS::Dump',
);

my @printed;
for my $class (values %class) {
	no strict 'refs';
	no warnings 'redefine';
	*{"${class}::info"} = sub {
		my ($fmt, @args) = @_;
		$fmt = '' unless defined($fmt);
		push @printed, @args ? sprintf($fmt, @args) : $fmt;
	};
	*{"${class}::bail"} = sub {
		my ($fmt, @args) = @_;
		die((@args ? sprintf($fmt, @args) : $fmt) . "\n");
	};
}

package StubBosh {
	sub new { my ($c, %o) = @_; bless {%o, calls => []}, $c }
	sub execute {
		my ($self, $opts, @args) = @_;
		push @{$self->{calls}}, {opts => $opts, args => [@args]};
		return ($self->{out}, $self->{rc}, $self->{err});
	}
}

package StubEnv {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub name { 'spec-lab' }
	sub features { @{$_[0]{features} // []} }
	sub deployment_name { 'spec-lab-juicefs' }
	sub bosh { $_[0]{bosh} }
	sub exodus_lookup {
		my ($self, $key, $default) = @_;
		return exists($self->{exodus}{$key}) ? $self->{exodus}{$key} : $default;
	}
}

package main;

my $meta_url = "postgres://juicefs\@10.99.1.17:5432/juicefs?sslmode=disable";

# run_addon runs perform with a stub BOSH, and returns the result, the error,
# what it printed, and the BOSH calls.
sub run_addon {
	my ($which, %o) = @_;
	@printed = ();
	my $bosh = StubBosh->new(out => $o{out} // '', rc => $o{rc} // 0, err => $o{err} // '');
	my $env = StubEnv->new(bosh => $bosh, exodus => exists($o{exodus}) ? $o{exodus} : {meta_url => $meta_url});
	my $hook = bless {env => $env, complete => 0}, $class{$which};
	my $result = eval { $hook->perform };
	return ($result, $@, join("\n", @printed), $bosh->{calls});
}

my $launcher = '/var/vcap/packages/juicefs-launcher/bin/juicefs-launcher';
my $config   = '/var/vcap/jobs/juicefs-volume/config/config.json';

# ---- status --------------------------------------------------------------

{
	is($class{status}->_remote_command, "sudo -n $launcher admin $config status",
		'status runs the launcher admin mode against the volume config');
	my ($result, $error, $out, $calls) = run_addon('status', out => "Volume: files\n");
	is($error, '', 'status completes') or diag $error;
	is(scalar(@$calls), 1, 'status makes one BOSH call');
	is_deeply($calls->[0]{args}, ['ssh', 'juicefs/0', '--results', '--command', "sudo -n $launcher admin $config status"],
		'status runs on juicefs/0 through bosh ssh');
	is($calls->[0]{opts}{deployment}, 'spec-lab-juicefs', 'status targets the environment deployment');
	like($out, qr/Volume: files/, 'status prints what the launcher printed');

	($result, $error) = run_addon('status', exodus => {});
	is($error, '', 'status needs no exodus data, because the launcher reads the config on the node');

	($result, $error) = run_addon('status', rc => 1, out => '', err => 'launcher failed');
	like($error, qr/status failed \(exit 1\)/, 'a failing status stops the addon');
}

# ---- dump ----------------------------------------------------------------

{
	my $cmd = $class{dump}->_remote_command('20261216T000000Z');
	like($cmd, qr{^sudo -n bash -c 'set -e;}, 'dump runs as root, which alone can read the volume job config');
	like($cmd, qr{/var/vcap/packages/juicefs-launcher/bin/juicefs-launcher admin /var/vcap/jobs/juicefs-volume/config/config\.json dump /var/vcap/data/juicefs-volume/dump/dump-20261216T000000Z\.json\.gz;},
		'dump runs the launcher admin dump action against the volume job config, writing a stamped file on the data disk');
	like($cmd, qr/install -d -m 0700 \/var\/vcap\/data\/juicefs-volume\/dump \/var\/vcap\/data\/juicefs-volume\/dump\/home;/, 'dump creates a root-only directory');
	like($cmd, qr/export HOME=\/var\/vcap\/data\/juicefs-volume\/dump\/home;/, 'dump gives JuiceFS a home under the dump directory');
	like($cmd, qr/echo JUICEFS_DUMP=\/var\/vcap\/data\/juicefs-volume\/dump\/dump-20261216T000000Z\.json\.gz'$/, 'dump prints the path of the file it wrote');
	unlike($cmd, qr{/proc/|environ|pgrep|juicefs-gateway|env\.sh}, 'dump no longer reads the environment of a running client or the gateway env.sh');
	unlike($cmd, qr{/packages/juicefs/bin/juicefs\b}, 'dump does not call juicefs directly, so the launcher supplies every secret');
	unlike($cmd, qr/META_PASSWORD|ACCESS_KEY|SECRET_KEY|SESSION_TOKEN|JFS_RSA_PASSPHRASE|keep-secret-key/, 'dump names no secret and never keeps the secret keys');

	my ($result, $error, $out, $calls) = run_addon('dump', out => "JUICEFS_DUMP=/var/vcap/data/juicefs-volume/dump/dump-x.json.gz\n");
	is($error, '', 'dump completes') or diag $error;
	is_deeply([@{$calls->[0]{args}}[0 .. 3]], ['ssh', 'juicefs/0', '--results', '--command'], 'dump runs on juicefs/0');
	like($out, qr{genesis spec-lab b scp juicefs/0:/var/vcap/data/juicefs-volume/dump/dump-x\.json\.gz \.}, 'dump prints the copy command');

	($result, $error) = run_addon('dump', exodus => {}, out => "JUICEFS_DUMP=/var/vcap/data/juicefs-volume/dump/dump-x.json.gz\n");
	is($error, '', 'dump needs no exodus data, because the launcher reads the config on the node');

	($result, $error) = run_addon('dump', rc => 1, out => '', err => 'launcher failed');
	like($error, qr/juicefs dump failed \(exit 1\)/, 'a failing dump stops the addon');
}

done_testing;
