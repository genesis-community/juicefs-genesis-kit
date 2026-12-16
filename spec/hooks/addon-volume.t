#!/usr/bin/env perl
# Proves that the status and dump addons run the right commands
# on the juicefs node, through the layout of the juicefs-ocfp release.  The
# status and rotate-keys addons go through the launcher's admin mode against
# the volume job's config.json.  The admin mode has no dump, so the dump
# addon sources the gateway job's env.sh where the gateway runs, and
# otherwise copies the metadata settings from the environment the launcher
# gave the volume job's JuiceFS client.  Neither may put a secret on a
# command line or in what it prints.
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
	my $cmd = $class{dump}->_remote_command($meta_url, '20261216T000000Z');
	like($cmd, qr{if \[ -r /var/vcap/jobs/juicefs-gateway/config/env\.sh \]; then \. /var/vcap/jobs/juicefs-gateway/config/env\.sh; else},
		'dump sources the gateway env.sh where the gateway runs');
	like($cmd, qr{pid=\$\(cat /var/vcap/sys/run/juicefs-volume/juicefs-volume\.pid},
		'without the gateway, dump finds the launcher through the volume job pidfile');
	like($cmd, qr{pgrep -P "\$pid" -x juicefs}, 'and finds the JuiceFS client the launcher started');
	like($cmd, qr{the juicefs-volume job is not running.*exit 3;}, 'and stops with a reason when that client is not running');
	like($cmd, qr{case "\$kv" in META_PASSWORD=\*\|SSL_CERT_FILE=\*\|SSL_CERT_DIR=\*\) export "\$kv";; esac; done < /proc/\$client/environ;},
		'and copies only the metadata password and the trust settings from that client');
	unlike($cmd, qr/ACCESS_KEY|SECRET_KEY|SESSION_TOKEN|JFS_RSA_PASSPHRASE/, 'dump copies no object store key and no passphrase');
	unlike($cmd, qr{juicefs-volume/config/env\.sh}, 'dump no longer reads the volume job env.sh, which the release does not render');
	like($cmd, qr{/var/vcap/packages/juicefs/bin/juicefs --no-agent dump "\$1" /var/vcap/data/juicefs-volume/dump/dump-20261216T000000Z\.json\.gz},
		'dump writes a stamped file on the data disk');
	like($cmd, qr/HOME=\/var\/vcap\/data\/juicefs-volume\/dump\/home/, 'dump gives JuiceFS a home under the dump directory');
	like($cmd, qr/' _ 'postgres:\/\/juicefs\@10\.99\.1\.17:5432\/juicefs\?sslmode=disable'$/, 'the URL is a quoted argument with no password');
	unlike($cmd, qr/META_PASSWORD=(?!\*)/, 'the command assigns no password');

	my ($result, $error, $out, $calls) = run_addon('dump', out => "JUICEFS_DUMP=/var/vcap/data/juicefs-volume/dump/dump-x.json.gz\n");
	is($error, '', 'dump completes') or diag $error;
	is_deeply([@{$calls->[0]{args}}[0 .. 3]], ['ssh', 'juicefs/0', '--results', '--command'], 'dump runs on juicefs/0');
	like($out, qr{genesis spec-lab b scp juicefs/0:/var/vcap/data/juicefs-volume/dump/dump-x\.json\.gz \.}, 'dump prints the copy command');

	($result, $error) = run_addon('dump', exodus => {});
	like($error, qr/Could not read meta_url/, 'dump needs the meta_url from the exodus data');
}

done_testing;
