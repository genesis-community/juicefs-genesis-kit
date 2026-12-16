#!/usr/bin/env perl
# Proves that the rotate-keys addon runs the launcher's `admin rotate-keys` on
# the juicefs node against the volume job's config.json, as the release's
# docs/object-store-key-rotation.md describes, that it passes on the reason
# when a rotation fails, and that it warns about the keys on the node's
# command line and about revoking the old keys.  No key reaches its command.
#
# Each case hands the hook a stub environment whose BOSH object records the
# ssh call.  Run it with `prove spec/hooks` or `perl spec/hooks/addon-rotate-keys.t`.

use v5.20;
use warnings;

use Cwd qw/abs_path/;
use File::Basename qw/dirname/;
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

my $hooks = abs_path(dirname(__FILE__).'/../../hooks');
require "$hooks/addon-rotate-keys~r.pm";
require "$hooks/addon-rotate-keys~r.pm";

my %class = (
	rotate => 'Genesis::Hook::Addon::JuiceFS::RotateKeys',
	rotate => 'Genesis::Hook::Addon::JuiceFS::RotateKeys',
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
	sub deployment_name { 'spec-lab-juicefs' }
	sub bosh { $_[0]{bosh} }
	sub exodus_lookup {
		my ($self, $key, $default) = @_;
		return exists($self->{exodus}{$key}) ? $self->{exodus}{$key} : $default;
	}
}

package main;

# run_addon runs perform with a stub BOSH, and returns the result, the error,
# what it printed, and the BOSH calls.
sub run_addon {
	my ($which, %o) = @_;
	@printed = ();
	my $bosh = StubBosh->new(out => $o{out} // '', rc => $o{rc} // 0, err => $o{err} // '');
	my $env = StubEnv->new(bosh => $bosh, exodus => {});
	my $hook = bless {env => $env, complete => 0}, $class{$which};
	my $result = eval { $hook->perform };
	return ($result, $@, join("\n", @printed), $bosh->{calls});
}

my $launcher = '/var/vcap/packages/juicefs-launcher/bin/juicefs-launcher';
my $config   = '/var/vcap/jobs/juicefs-volume/config/config.json';

# ---- rotate-keys ---------------------------------------------------------

{
	is($class{rotate}->_remote_command, "sudo -n $launcher admin $config rotate-keys",
		'rotate-keys runs the launcher admin rotate-keys action');
	my ($result, $error, $out, $calls) = run_addon('rotate', out => "secret-key: updated\n");
	is($error, '', 'rotate-keys completes') or diag $error;
	is(scalar(@$calls), 1, 'rotate-keys makes one BOSH call');
	is_deeply($calls->[0]{args}, ['ssh', 'juicefs/0', '--results', '--command', "sudo -n $launcher admin $config rotate-keys"],
		'rotate-keys runs on juicefs/0 through bosh ssh');
	like($out, qr/secret-key: updated/, 'rotate-keys prints what the launcher printed');
	like($out, qr/process list/, 'rotate-keys says that the keys are on the node command line for a moment');
	like($out, qr/old keys/i, 'rotate-keys reminds the operator to revoke the old keys afterward');

	($result, $error) = run_addon('rotate', rc => 1, out => '', err => 'rotate-keys failed, so the filesystem keeps its current object store keys');
	like($error, qr/rotate-keys failed \(exit 1\)/, 'a failing rotation stops the addon');
	like($error, qr/keeps its current object store keys/, 'and passes on the reason the launcher gave');
}

done_testing;
