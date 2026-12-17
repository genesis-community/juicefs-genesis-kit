#!/usr/bin/env perl
# Proves that the pre-deploy hook checks the merged manifest of a resolute
# deploy, which is the last place an override of the stemcells or of the bpm
# release can show up.  It also proves the noble bpm guard, the check that
# the API certificate names the node address, and the check that the RustFS
# deployment supplies the object store.
#
# Each case writes a small manifest, points GENESIS_MANIFEST_FILE at it, and
# runs the hook's resolute check.  spruce converts the manifest, as it does
# in a real deploy.  Run it with `prove spec/hooks` or
# `perl spec/hooks/pre-deploy.t`.

use v5.20;
use warnings;

use Cwd qw/abs_path/;
use File::Basename qw/dirname/;
use File::Temp qw/tempdir/;
use JSON::PP ();
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

chomp(my $spruce = `command -v spruce`);
plan skip_all => 'spruce is not installed' unless $spruce;

my $hooks = abs_path(dirname(__FILE__).'/../../hooks');
my $work  = tempdir('juicefs-predeploy-test-XXXXXX', TMPDIR => 1, CLEANUP => 1);
require "$hooks/pre-deploy.pm";

# check runs the resolute check on a manifest and returns whether it passed
# and what it printed.
sub check {
	my ($manifest) = @_;
	open(my $fh, '>', "$work/manifest.yml") or die;
	print {$fh} $manifest;
	close($fh);
	local $ENV{GENESIS_MANIFEST_FILE} = "$work/manifest.yml";
	my $hook = bless {label => 'pre-deploy'}, 'Genesis::Hook::PreDeploy::JuiceFS';
	my $ok = eval { $hook->_check_resolute; 1 };
	return ($ok, $@ // '');
}

my $resolute = "stemcells:\n- alias: default\n  os: ubuntu-resolute\n  version: \"0.184\"\n";
my $noble    = "stemcells:\n- alias: default\n  os: ubuntu-noble\n  version: latest\n";
sub bpm { "releases:\n- name: juicefs\n  version: 0.2.0+dev.1\n- name: bpm\n  version: $_[0]\n" }

my ($ok, $error);

($ok, $error) = check($resolute . bpm('1.4.41'));
ok($ok, 'resolute stemcells with bpm 1.4.41 pass') or diag($error);

($ok, $error) = check($resolute . bpm('1.5.0'));
ok($ok, 'a newer bpm passes') or diag($error);

($ok, $error) = check($noble . bpm('1.4.41'));
ok(!$ok, 'a noble stemcell is refused');
like($error, qr/ubuntu-noble/, 'the refusal names the stemcell os');

($ok, $error) = check($resolute . "- alias: extra\n  os: ubuntu-jammy\n  version: latest\n" . bpm('1.4.41'));
ok(!$ok, 'a second stemcell on another os is refused');
like($error, qr/extra/, 'the refusal names the stemcell alias');

($ok, $error) = check($resolute . bpm('1.4.22'));
ok(!$ok, 'bpm 1.4.22 is refused');
like($error, qr/1\.4\.22/, 'the refusal names the bpm version');

($ok, $error) = check($resolute . bpm('latest'));
ok(!$ok, 'bpm latest is refused');

($ok, $error) = check($resolute . "releases:\n- name: juicefs\n  version: 0.2.0+dev.1\n");
ok(!$ok, 'a manifest without bpm is refused');

($ok, $error) = check(bpm('1.4.41'));
ok(!$ok, 'a manifest without stemcells is refused');

{
	local $ENV{GENESIS_MANIFEST_FILE} = "$work/missing.yml";
	my $hook = bless {label => 'pre-deploy'}, 'Genesis::Hook::PreDeploy::JuiceFS';
	ok(!eval { $hook->_check_resolute; 1 }, 'a missing manifest is refused');
}

# ---- noble bpm ------------------------------------------------------------

sub manifest_of {
	my ($yaml) = @_;
	open(my $fh, '>', "$work/manifest.yml") or die;
	print {$fh} $yaml;
	close($fh);
	local $ENV{GENESIS_MANIFEST_FILE} = "$work/manifest.yml";
	return bless({label => 'pre-deploy'}, 'Genesis::Hook::PreDeploy::JuiceFS')->_manifest;
}

sub noble_ok {
	my ($yaml) = @_;
	my $manifest = manifest_of($yaml);
	my $hook = bless {label => 'pre-deploy'}, 'Genesis::Hook::PreDeploy::JuiceFS';
	my $ok = eval { $hook->_check_noble_bpm($manifest); 1 };
	return ($ok, $@ // '');
}

($ok, $error) = noble_ok($noble . bpm('1.4.22'));
ok($ok, 'noble with bpm 1.4.22 passes') or diag($error);

($ok, $error) = noble_ok($noble . bpm('1.4.31'));
ok(!$ok, 'noble with bpm 1.4.31 is refused');
like($error, qr/1\.4\.31/, 'the refusal names bpm 1.4.31');

($ok, $error) = noble_ok($noble . bpm('latest'));
ok(!$ok, 'noble with bpm latest is refused');

($ok, $error) = noble_ok($noble . "releases:\n- name: bpm\n");
ok(!$ok, 'noble with a bpm release that has no version is refused');

# ---- stub environment --------------------------------------------------

package StubVault {
	sub new { my ($c, %o) = @_; bless {%o, calls => []}, $c }
	sub get {
		my ($self, $path, $key) = @_;
		push @{$self->{calls}}, "$path:$key";
		return $self->{data}{"$path:$key"};
	}
}

package StubBosh {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub execute {
		my ($self, $opts, @args) = @_;
		die "unexpected bosh command: @args\n" unless $args[0] eq 'instances';
		die "bosh is unreachable\n" if ($self->{rc} // 0) eq 'die';
		return ($self->{out} // '', $self->{rc} // 0, $self->{err} // '');
	}
}

package StubEnv {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub name { 'spec' }
	sub deployment_name { 'spec-juicefs' }
	sub secrets_base { '/secret/spec/juicefs/' }
	sub vault { $_[0]{vault} }
	sub bosh { $_[0]{bosh} }
	sub manifest_lookup {
		my ($self, $key, $default) = @_;
		return exists($self->{meta}{$key}) ? $self->{meta}{$key} : $default;
	}
	sub lookup {
		my ($self, $key, $default) = @_;
		return exists($self->{params}{$key}) ? $self->{params}{$key} : $default;
	}
	sub secrets_mount { '/secret/' }
	sub exodus_lookup {
		my ($self, $key, $default, $for) = @_;
		my $data = $self->{exodus}{$for // ''};
		return $default unless defined($data);
		return $data if $key eq '.';
		return exists($data->{$key}) ? $data->{$key} : $default;
	}
}

package main;

# flat strips colour codes and the terminal wrapping from an error.
sub flat { (my $e = $_[0] // '') =~ s/\e\[[0-9;]*m//g; $e =~ s/\s+/ /g; $e }

sub hook_with { bless {label => 'pre-deploy', env => StubEnv->new(@_)}, 'Genesis::Hook::PreDeploy::JuiceFS' }

# Quiet the hook's informational output.
{
	no warnings 'redefine';
	*Genesis::Hook::PreDeploy::JuiceFS::info    = sub {};
	*Genesis::Hook::PreDeploy::JuiceFS::warning = sub {};
}

# ---- object store ----------------------------------------------------------

{
	my $rustfs = {s3_api_url => 'https://rustfs-host:9000', access_key => 'access_key', ca => 'ca'};
	my $secret_path = '/secret/spec/rustfs/credentials:secret_key';

	my $try = sub {
		my (%o) = @_;
		my $hook = hook_with(
			vault  => StubVault->new(data => $o{vault} // {$secret_path => 'secret_key'}),
			exodus => $o{exodus} // {'spec/rustfs' => $rustfs},
			params => $o{params} // {},
		);
		$hook->{features} = $o{features} // [];
		my $ok = eval { $hook->_check_object_store; 1 };
		return ($ok, flat($@));
	};
	{
		no warnings 'redefine';
		*Genesis::Hook::PreDeploy::JuiceFS::want_feature = sub { my ($s, $f) = @_; scalar grep {$_ eq $f} @{$s->{features}} };
		*Genesis::Hook::PreDeploy::JuiceFS::want_feature = sub { my ($s, $f) = @_; scalar grep {$_ eq $f} @{$s->{features}} };
	}

	my ($ok, $error) = $try->();
	ok($ok, 'the RustFS exodus data and secret key pass') or diag($error);

	($ok, $error) = $try->(exodus => {});
	ok(!$ok, 'missing RustFS exodus data is refused');
	like($error, qr{no RustFS exodus data under spec/rustfs}, 'the refusal names the exodus path');
	like($error, qr{Deploy RustFS first}, 'the refusal says to deploy RustFS');

	($ok, $error) = $try->(exodus => {'spec/rustfs' => {s3_api_url => 'https://rustfs-host:9000'}});
	ok(!$ok, 'RustFS exodus data without the access key and CA is refused');
	like($error, qr{lacks access_key, ca}, 'the refusal names the missing keys');

	($ok, $error) = $try->(vault => {});
	ok(!$ok, 'a missing RustFS secret key is refused');
	like($error, qr{/secret/spec/rustfs/credentials:secret_key}, 'the refusal names the Vault path');

	($ok, $error) = $try->(params => {'params.rustfs_env' => 'other'}, exodus => {'other/rustfs' => $rustfs},
		vault => {'/secret/other/rustfs/credentials:secret_key' => 'secret_key'});
	ok($ok, 'params.rustfs_env points the lookup at another environment') or diag($error);

	($ok, $error) = $try->(params => {'params.rustfs_vault_prefix' => 'custom/prefix'},
		vault => {'/secret/custom/prefix/credentials:secret_key' => 'secret_key'});
	ok($ok, 'params.rustfs_vault_prefix moves the secret key lookup') or diag($error);

	($ok, $error) = $try->(features => ['external-s3'], exodus => {}, vault => {});
	ok($ok, 'external-s3 skips the RustFS lookup') or diag($error);
}

# ---- API certificate address -----------------------------------------------

chomp(my $openssl = `command -v openssl`);
SKIP: {
	skip 'openssl is not installed', 5 unless $openssl;

	my $n = 0;
	my $cert_naming = sub {
		my $san = join(',', map {"IP:$_"} @_);
		$n++;
		system($openssl, 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
			'-subj', '/CN=juicefs.bosh', '-addext', "subjectAltName=DNS:juicefs.bosh,$san",
			'-keyout', "$work/k$n.pem", '-out', "$work/c$n.pem") == 0
			and -s "$work/c$n.pem" or die "could not make a test certificate";
		open(my $fh, '<', "$work/c$n.pem") or die;
		return do { local $/; <$fh> };
	};
	open(my $saved, '>&', \*STDERR) or die;
	open(STDERR, '>', '/dev/null');
	my $named = $cert_naming->('127.0.0.1', '10.99.1.30');
	my $old   = $cert_naming->('127.0.0.1', '10.99.1.29');
	my $v6    = $cert_naming->('127.0.0.1', 'fd00:0:0:0:0:0:0:5');
	open(STDERR, '>&', $saved);

	my $path = '/secret/spec/juicefs/certs/api:certificate';
	my $try = sub {
		my ($cert, $ip) = @_;
		my $hook = hook_with(
			vault => StubVault->new(data => {$path => $cert}),
			meta  => defined($ip) ? {'meta.api_cert_ip' => $ip} : {},
		);
		my $ok = eval { $hook->_check_api_cert({}); 1 };
		return ($ok, flat($@));
	};

	my ($ok, $error) = $try->($named, '10.99.1.30');
	ok($ok, 'a certificate that names the node address passes') or diag($error);

	($ok, $error) = $try->($old, '10.99.1.30');
	ok(!$ok, 'a certificate that names another address is refused');
	like($error, qr{rotate-secrets certs/api}, 'the refusal says to rotate the certificate');

	($ok, $error) = $try->($v6, 'fd00::5');
	ok($ok, 'an IPv6 address compares equal in any spelling') or diag($error);

	($ok, $error) = $try->($old, undef);
	ok($ok, 'no known node address means nothing to check') or diag($error);
}

# ---- PostgreSQL major version ------------------------------------------------

{
	# The target version comes from the merged manifest, and the version of the
	# last deploy comes from the exodus data of this environment.
	my $manifest = sub {
		my ($version) = @_;
		return {instance_groups => [
			{name => 'juicefs', jobs => [{name => 'juicefs-volume'}]},
			{name => 'postgres', jobs => [{name => 'postgres',
				properties => {databases => {defined($version) ? (version => $version) : ()}}}]},
		]};
	};
	my $try = sub {
		my (%o) = @_;
		my $hook = hook_with(
			exodus => defined($o{exodus}) ? {'' => $o{exodus}} : {},
			params => $o{params} // {},
		);
		$hook->{features} = $o{features} // [];
		my $ok = eval { $hook->_check_postgres_major($o{manifest} // $manifest->($o{target})); 1 };
		return ($ok, flat($@));
	};

	my ($ok, $error) = $try->(target => 16);
	ok($ok, 'an environment with no previous deploy passes') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16}, features => ['external-meta'],
		manifest => {instance_groups => [{name => 'juicefs', jobs => []}]});
	ok($ok, 'an external database has no bundled version to guard') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16, features => 'resolute'}, features => ['external-meta']);
	ok($ok, 'the external-meta feature skips the guard') or diag($error);

	($ok, $error) = $try->(target => 16, exodus => {postgres_version => 16});
	ok($ok, 'the same major version passes') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 18});
	ok($ok, 'the same major version passes on 18') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16});
	ok(!$ok, 'a move from 16 to 18 is refused');
	like($error, qr/\b16\b.*\b18\b/, 'the refusal names both versions');
	like($error, qr/params\.postgres_version/, 'the refusal names the pin param');
	like($error, qr/params\.postgres_allow_major_upgrade/, 'the refusal names the acknowledgement param');

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16},
		params => {'params.postgres_allow_major_upgrade' => 1});
	ok($ok, 'the acknowledgement lets the upgrade through') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16},
		params => {'params.postgres_allow_major_upgrade' => 'false'});
	ok(!$ok, 'an acknowledgement of false does not count');

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16},
		params => {'params.postgres_allow_major_upgrade' => 'yes please'});
	ok(!$ok, 'an acknowledgement that is not a boolean does not count');

	# env->lookup hands a YAML boolean back as a JSON boolean object.
	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16},
		params => {'params.postgres_allow_major_upgrade' => JSON::PP::true});
	ok($ok, 'a YAML boolean true lets the upgrade through') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16},
		params => {'params.postgres_allow_major_upgrade' => JSON::PP::false});
	ok(!$ok, 'a YAML boolean false does not count');

	($ok, $error) = $try->(target => 18, exodus => {postgres_version => 16},
		params => {'params.postgres_allow_major_upgrade' => []});
	ok(!$ok, 'a reference that is not a boolean does not count');

	($ok, $error) = $try->(target => 16, exodus => {postgres_version => 18},
		params => {'params.postgres_allow_major_upgrade' => 1});
	ok(!$ok, 'a move from 18 to 16 is refused even with the acknowledgement');
	like($error, qr/\b18\b.*\b16\b/, 'the downgrade refusal names both versions');
	like($error, qr/downgrade/, 'the downgrade refusal says that PostgreSQL cannot downgrade');

	($ok, $error) = $try->(target => 'seventeen', exodus => {postgres_version => 16});
	ok(!$ok, 'a version that is not a number is refused');
	like($error, qr/seventeen/, 'the refusal names the bad value');

	# An exodus from before the kit recorded the version.
	($ok, $error) = $try->(target => 16, exodus => {features => 'webdav,mount'});
	ok($ok, 'a noble environment from before the record stays on 16') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {features => 'webdav,mount'});
	ok(!$ok, 'a noble environment from before the record is refused a move to 18');
	like($error, qr/did not record/, 'the refusal says that the last deploy recorded no version');
	like($error, qr/\b16\b.*\b18\b/, 'the refusal names both versions');

	($ok, $error) = $try->(target => 18, exodus => {features => 'webdav,mount'},
		params => {'params.postgres_allow_major_upgrade' => 'true'});
	ok($ok, 'the acknowledgement lets a legacy upgrade through') or diag($error);

	($ok, $error) = $try->(target => 16, exodus => {});
	ok($ok, 'an exodus with no features is read as noble, and 16 passes') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {});
	ok(!$ok, 'an exodus with no features is refused a move to 18');

	($ok, $error) = $try->(target => 16, exodus => {features => 'resolute'});
	ok($ok, 'a legacy resolute environment that asks for 16 passes, because 16 on 18 data fails loudly') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {features => 'webdav,resolute'});
	ok(!$ok, 'a legacy resolute environment may hold 16 or 18, so a target of 18 is refused');
	like($error, qr/16 or 18/, 'the refusal says the data is on 16 or 18');

	($ok, $error) = $try->(target => 18, exodus => {features => 'webdav,resolute'},
		params => {'params.postgres_allow_major_upgrade' => 1});
	ok($ok, 'the acknowledgement lets a legacy resolute environment through') or diag($error);

	($ok, $error) = $try->(target => 18, exodus => {features => 'external-meta,resolute'});
	ok($ok, 'an environment that was on an external database had no bundled data') or diag($error);

	($ok, $error) = $try->(manifest => $manifest->(undef), exodus => {postgres_version => 16});
	ok($ok, 'a manifest that does not name a version has nothing to compare') or diag($error);
}

done_testing;
