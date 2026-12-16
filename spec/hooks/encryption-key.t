#!/usr/bin/env perl
# Proves that a new environment with the encryption feature gets an RSA
# private key that the passphrase in Vault protects, that neither the key
# nor the passphrase reaches a command line, that an existing key is never
# touched, and that the check hook warns, without failing, about an existing
# key that has no passphrase protection.
#
# The stub Vault records every `safe set` and reads the files that the hook
# names, so the test sees exactly what the hook would store.  Run it with
# `prove spec/hooks` or `perl spec/hooks/encryption-key.t`.

use v5.20;
use warnings;

use Cwd qw/abs_path/;
use File::Basename qw/dirname/;
use File::Temp qw/tempdir/;
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

my $hooks = abs_path(dirname(__FILE__).'/../../hooks');
require "$hooks/blueprint.pm";
require "$hooks/check.pm";

my $base = '/secret/spec/lab/juicefs/';

package StubVault {
	sub new { my ($c, %o) = @_; bless {data => {%{$o{data} || {}}}, argv => []}, $c }
	sub has {
		my ($self, $path, $key) = @_;
		return defined($self->{data}{"$path:$key"}) ? 1 : 0;
	}
	sub get {
		my ($self, $path, $key) = @_;
		return $self->{data}{"$path:$key"};
	}
	# Only `set PATH KEY@FILE...` is used, and it reads each file as safe does.
	sub query {
		my ($self, @args) = @_;
		shift @args if ref($args[0]) eq 'HASH';
		push @{$self->{argv}}, [@args];
		my ($cmd, $path, @pairs) = @args;
		die "unexpected vault command $cmd" unless $cmd eq 'set';
		for my $pair (@pairs) {
			my ($key, $file) = $pair =~ /^([^@=]+)\@(.+)$/ or die "pair '$pair' is not KEY\@FILE";
			open(my $fh, '<', $file) or die "cannot read $file: $!";
			local $/;
			$self->{data}{"$path:$key"} = <$fh>;
			close $fh;
		}
		return ('', 0);
	}
}

package StubEnv {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub secrets_base { '/secret/spec/lab/juicefs/' }
	sub vault { $_[0]{vault} }
}

package main;

sub hook {
	my ($class, $vault, @features) = @_;
	my %want = map {$_ => 1} @features;
	no strict 'refs';
	our $count++;
	my $sub = "${class}::Stub$count";
	@{"${sub}::ISA"} = ($class);
	*{"${sub}::want_feature"} = sub { $want{$_[1]} ? 1 : 0 };
	return bless {env => StubEnv->new(vault => $vault)}, $sub;
}

my $blueprint = 'Genesis::Hook::Blueprint::JuiceFS';
my $check     = 'Genesis::Hook::Check::JuiceFS';

# A new environment gets a protected key and a passphrase.
{
	my $vault = StubVault->new;
	my $hook  = hook($blueprint, $vault, 'encryption');
	$hook->_ensure_encryption_key;

	my $private    = $vault->get("${base}encryption/rsa", 'private');
	my $public     = $vault->get("${base}encryption/rsa", 'public');
	my $passphrase = $vault->get("${base}encryption", 'passphrase');

	ok(defined($private) && defined($public) && defined($passphrase), 'the key pair and the passphrase are stored');
	like($passphrase // '', qr/^[a-zA-Z0-9]{48}$/, 'the passphrase is 48 alphanumeric characters');
	like($private // '', qr/Proc-Type: 4,ENCRYPTED/, 'the private key is a passphrase-encrypted PEM that the JuiceFS client can read');

	my $dir = tempdir(CLEANUP => 1);
	for my $file (qw/key pub/) {
		open(my $fh, '>', "$dir/$file") or die;
		print $fh ($file eq 'key' ? $private : $public);
		close $fh;
	}
	local $ENV{JFS_TEST_PASS} = $passphrase;
	my $mod_priv = qx{openssl rsa -noout -modulus -passin env:JFS_TEST_PASS -in "$dir/key" 2>/dev/null};
	my $mod_pub  = qx{openssl rsa -noout -modulus -pubin -in "$dir/pub" 2>/dev/null};
	ok($mod_priv ne '' && $mod_priv eq $mod_pub, 'the passphrase decrypts the key, and the public key matches it');
	local $ENV{JFS_TEST_WRONG} = 'not-the-passphrase';
	my $wrong = system(qq{openssl rsa -noout -passin env:JFS_TEST_WRONG -in "$dir/key" >/dev/null 2>&1});
	isnt($wrong, 0, 'a wrong passphrase does not decrypt the key');
	like(qx{openssl rsa -noout -text -pubin -in "$dir/pub" 2>/dev/null}, qr/4096 bit/, 'the key has 4096 bits');

	my $argv = join(' ', map {@$_} @{$vault->{argv}});
	unlike($argv, qr/\Q$passphrase\E/, 'the passphrase is on no vault command line');
	unlike($argv, qr/BEGIN/, 'the key is on no vault command line');
}

# An existing passphrase is kept, and the new key uses it.
{
	my $vault = StubVault->new(data => {"${base}encryption:passphrase" => 'existingpassphrase0123456789existingpassphrase01234'});
	hook($blueprint, $vault, 'encryption')->_ensure_encryption_key;
	is($vault->get("${base}encryption", 'passphrase'), 'existingpassphrase0123456789existingpassphrase01234', 'an existing passphrase is not replaced');
	like($vault->get("${base}encryption/rsa", 'private') // '', qr/ENCRYPTED/, 'the new key is protected by the existing passphrase');
}

# An existing key is never touched, even one without protection.
{
	my $vault = StubVault->new(data => {
		"${base}encryption/rsa:private" => "-----BEGIN RSA PRIVATE KEY-----\nplain\n-----END RSA PRIVATE KEY-----\n",
		"${base}encryption/rsa:public"  => "pub\n",
		"${base}encryption:passphrase"  => 'p' x 48,
	});
	hook($blueprint, $vault, 'encryption')->_ensure_encryption_key;
	is(scalar(@{$vault->{argv}}), 0, 'an existing key causes no write');
}

# Without the feature nothing is written.
{
	my $vault = StubVault->new;
	hook($blueprint, $vault)->_ensure_encryption_key;
	is(scalar(@{$vault->{argv}}), 0, 'an environment without the feature gets no key');
}

# The check hook warns about an unprotected key and never fails.
{
	my @info;
	no warnings 'redefine';
	local *Genesis::Hook::Check::info = sub { push @info, sprintf($_[0], @_[1..$#_]) };

	my $plain = StubVault->new(data => {"${base}encryption/rsa:private" => "-----BEGIN RSA PRIVATE KEY-----\nplain\n-----END RSA PRIVATE KEY-----\n"});
	my $ok = hook($check, $plain, 'encryption')->check_encryption;
	ok($ok, 'an unprotected key does not fail the check');
	like(join("\n", @info), qr/not passphrase-protected/, 'the check warns that the key is not passphrase-protected');
	like(join("\n", @info), qr/anyone who can read it from Vault/, 'the warning says what that means');
	unlike(join("\n", @info), qr/plain/, 'the warning never prints the key');

	@info = ();
	my $protected = StubVault->new(data => {"${base}encryption/rsa:private" => "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES-256-CBC,00\n\nx\n-----END RSA PRIVATE KEY-----\n"});
	ok(hook($check, $protected, 'encryption')->check_encryption, 'a protected key passes');
	unlike(join("\n", @info), qr/not passphrase-protected/, 'a protected key draws no warning');

	@info = ();
	ok(hook($check, StubVault->new, 'encryption')->check_encryption, 'a missing key passes, because add-secrets has not run yet');
	@info = ();
	ok(hook($check, $plain)->check_encryption, 'an environment without the feature passes');
	is(scalar(@info), 0, 'an environment without the feature says nothing');
}

done_testing;
