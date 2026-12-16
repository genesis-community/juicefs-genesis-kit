#!/usr/bin/env perl
# Proves that the acceptance addon runs the juicefs-acceptance-tests errand
# only where the cf-volume-service feature is on, that the smoke and mc
# addons, which need the S3 gateway, refuse to run where the feature has
# dropped it, and that the dump addon, which needs only the metadata, still
# runs there.
#
# Each case hands the hook a stub environment whose BOSH object records the
# calls.  Run it with `prove spec/hooks` or
# `perl spec/hooks/addon-cf-volume-service.t`.

use v5.20;
use warnings;

use Cwd qw/abs_path/;
use File::Basename qw/dirname/;
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

my $hooks = abs_path(dirname(__FILE__).'/../../hooks');
require "$hooks/addon.pm";
require "$hooks/addon-acceptance~a.pm";
require "$hooks/addon-smoke~s.pm";
require "$hooks/addon-mc~m.pm";
require "$hooks/addon-dump~d.pm";

my %class = (
	acceptance => 'Genesis::Hook::Addon::JuiceFS::Acceptance',
	smoke      => 'Genesis::Hook::Addon::JuiceFS::Smoke',
	mc         => 'Genesis::Hook::Addon::JuiceFS::Mc',
	dump       => 'Genesis::Hook::Addon::JuiceFS::Dump',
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
	sub run_errand {
		my ($self, @args) = @_;
		push @{$self->{calls}}, ['run_errand', @args];
		die "errand failed\n" if $self->{fail};
		return 1;
	}
	sub execute {
		my ($self, $opts, @args) = @_;
		push @{$self->{calls}}, ['execute', @args];
		return ($self->{out} // '', 0, '');
	}
}

package StubEnv {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub name { 'spec-lab' }
	sub deployment_name { 'spec-lab-juicefs' }
	sub bosh { $_[0]{bosh} }
	sub features { @{$_[0]{features}} }
	sub secrets_base { 'secret/spec/lab/juicefs/' }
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
	my $bosh = StubBosh->new(fail => $o{fail}, out => $o{out});
	my $env  = StubEnv->new(
		bosh     => $bosh,
		features => $o{features} // [],
		exodus   => {meta_url => 'postgres://juicefs@10.99.1.17:5432/juicefs', s3_url => 'https://10.99.1.16:9000', access_key => 'k'},
	);
	my $hook = bless {env => $env, complete => 0}, $class{$which};
	my $result = eval { $hook->perform };
	return ($result, $@, join("\n", @printed), $bosh->{calls});
}

# ---- dispatch ------------------------------------------------------------

{
	ok((grep {$_ eq 'acceptance'} Genesis::Hook::Addon::JuiceFS->valid_addons), 'acceptance is a valid addon');
	is(Genesis::Hook::Addon::JuiceFS->addon_name_for('a'), 'acceptance', 'a is the shortcut for acceptance');
}

# ---- acceptance ----------------------------------------------------------

{
	my ($result, $error, $out, $calls) = run_addon('acceptance', features => ['cf-volume-service']);
	is($error, '', 'acceptance completes') or diag $error;
	is_deeply($calls, [['run_errand', 'juicefs-acceptance-tests']], 'acceptance runs the juicefs-acceptance-tests errand');
	like($out, qr/acceptance tests passed/, 'acceptance reports the result');

	($result, $error, $out, $calls) = run_addon('acceptance', features => ['cf-volume-service'], fail => 1);
	like($error, qr/errand failed/, 'a failing errand stops the addon');

	($result, $error, $out, $calls) = run_addon('acceptance', features => []);
	like($error, qr/runs only with the .*cf-volume-service.* feature/, 'acceptance refuses without cf-volume-service');
	is(scalar(@$calls), 0, 'acceptance makes no BOSH call without cf-volume-service');
}

# ---- addons that need the gateway ---------------------------------------

for my $which (qw/smoke mc/) {
	my ($result, $error, $out, $calls) = run_addon($which, features => ['cf-volume-service']);
	like($error, qr/cf-volume-service.* feature drops the S3 gateway/, "$which refuses with cf-volume-service");
	is(scalar(@$calls), 0, "$which makes no BOSH call with cf-volume-service");
}

# ---- dump, which needs only the metadata ---------------------------------

{
	my ($result, $error, $out, $calls) = run_addon('dump',
		features => ['cf-volume-service'],
		out      => "JUICEFS_DUMP=/var/vcap/data/juicefs-volume/dump/dump-x.json.gz\n");
	is($error, '', 'dump still runs with cf-volume-service') or diag $error;
	is(scalar(@$calls), 1, 'dump makes one BOSH call');
	is_deeply([@{$calls->[0]}[1 .. 4]], ['ssh', 'juicefs/0', '--results', '--command'], 'dump runs on juicefs/0');
	like($out, qr{b scp juicefs/0:/var/vcap/data/juicefs-volume/dump/dump-x\.json\.gz}, 'dump prints the copy command');
}

{
	my ($result, $error, $out, $calls) = run_addon('smoke', features => []);
	is($error, '', 'smoke still runs without cf-volume-service') or diag $error;
	is_deeply($calls, [['run_errand', 'smoke-tests']], 'smoke still runs the smoke-tests errand');
}

done_testing;
