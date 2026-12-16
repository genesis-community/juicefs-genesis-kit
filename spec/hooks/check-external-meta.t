#!/usr/bin/env perl
# Proves that the check hook turns the metadata URL of release 0.1.0 into the
# params of the external-meta feature, that it never prints a password from
# that URL, and that it names the engines the release no longer supports.
#
# Each case hands the hook a stub environment whose Vault holds the old URL.
# Run it with `prove spec/hooks` or `perl spec/hooks/check-external-meta.t`.

use v5.20;
use warnings;

use Cwd qw/abs_path/;
use File::Basename qw/dirname/;
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

my $hooks = abs_path(dirname(__FILE__).'/../../hooks');
require "$hooks/check.pm";

my $class = 'Genesis::Hook::Check::JuiceFS';

package StubVault {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub get {
		my ($self, $path, $key) = @_;
		return $self->{data}{"$path:$key"};
	}
}

package StubEnv {
	sub new { my ($c, %o) = @_; bless {%o}, $c }
	sub secrets_base { '/secret/spec/lab/juicefs/' }
	sub vault { $_[0]{vault} }
}

package main;

# message returns what the hook says about an old URL, or undef when the
# environment has no such key.
sub message {
	my ($url) = @_;
	my $vault = StubVault->new(data => defined($url) ? {'/secret/spec/lab/juicefs/metadata:url' => $url} : {});
	my $hook = bless {env => StubEnv->new(vault => $vault)}, $class;
	return $hook->_release_0_1_metadata_params;
}

is(message(undef), undef, 'an environment without the old key gets no message');
is(message(''), undef, 'an empty old key gets no message');

{
	my $m = message('postgres://juicefs@db.example.com:5432/juicefs?sslmode=require');
	like($m, qr{/secret/spec/lab/juicefs/metadata still holds the metadata URL of release 0\.1\.0 at metadata:url}, 'the message names the old key');
	like($m, qr/metadata_type: postgres, metadata_host: db\.example\.com, metadata_port: 5432, metadata_database: juicefs, metadata_user: juicefs, metadata_options: sslmode=require/,
		'a PostgreSQL URL becomes the six params');
	unlike($m, qr/password/i, 'a URL without a password does not mention one');
}

{
	my $m = message('postgresql://app:s3cr3t%21@[2001:db8::5]/files');
	like($m, qr/metadata_type: postgres, metadata_host: 2001:db8::5, metadata_port: 5432, metadata_database: files, metadata_user: app/,
		'postgresql is read as postgres, an IPv6 host loses its brackets, and the port defaults');
	unlike($m, qr/metadata_options/, 'a URL without a query sets no options');
	unlike($m, qr/s3cr3t/, 'a password in the URL is never printed');
	like($m, qr/carried a password.*only at metadata:password/, 'the message says where the password belongs');
}

{
	my $m = message('mysql://juicefs:hunter2@(10.0.0.9:3307)/juicefs?parseTime=true&password=hunter2');
	like($m, qr/metadata_type: mysql, metadata_host: 10\.0\.0\.9, metadata_port: 3307, metadata_database: juicefs, metadata_user: juicefs, metadata_options: parseTime=true\b/,
		'a MySQL URL becomes the params, and the options keep only what is not a password');
	unlike($m, qr/hunter2/, 'no password from a MySQL URL is printed');
}

{
	my $m = message('mysql://juicefs@(db.example.com)/juicefs');
	like($m, qr/metadata_port: 3306/, 'a MySQL URL without a port gets the MySQL default');
}

for my $url ('redis://redis.example.com:6379/1', 'sqlite3:///var/vcap/store/meta.db', 'tikv://pd1:2379/juicefs') {
	my $m = message($url);
	like($m, qr/which the JuiceFS release no longer supports/, "the engine of $url is named as unsupported");
	unlike($m, qr/metadata_type:/, "no params are suggested for $url");
}

like(message('not a url'), qr/The engine is not a URL/, 'text that is not a URL is called out');
like(message('postgres://juicefs@/juicefs'), qr/no host that the kit can read/, 'a URL with no host asks for the params by hand');

done_testing;
