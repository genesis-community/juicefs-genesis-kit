package spec_test

import (
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	. "github.com/genesis-community/testkit/v2/testing"
	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	gtypes "github.com/onsi/gomega/types"
)

var _ = BeforeSuite(func() {
	_, filename, _, _ := runtime.Caller(0)
	KitDir, _ = filepath.Abs(filepath.Join(filepath.Dir(filename), "../"))

	// Every genesis command probes the stub director, which refuses the
	// connection. Genesis arms a GENESIS_NETWORK_TIMEOUT alarm for that probe
	// and leaves it armed when the connect fails, so a command still running
	// when it fires dies with SIGALRM. The default of 10 seconds is shorter
	// than an ocfp check takes on a busy machine.
	if os.Getenv("GENESIS_NETWORK_TIMEOUT") == "" {
		os.Setenv("GENESIS_NETWORK_TIMEOUT", "600")
	}
})

// refused matches the combined output of a genesis command that printed the
// given message and then exited non-zero. testkit appends
// "process: '<command>' exited with: <code>" to that output. Genesis wraps
// long messages to the terminal width, so each space in the message matches
// any run of whitespace, line breaks and indentation included.
func refused(message string) gtypes.GomegaMatcher {
	words := strings.Fields(message)
	for i, word := range words {
		words[i] = regexp.QuoteMeta(word)
	}
	return And(
		MatchRegexp(strings.Join(words, `\s+`)),
		MatchRegexp(`exited with: [1-9][0-9]*\n`),
	)
}

// refusedEverywhere expects the blueprint to refuse an environment at every
// stage that reads it.
func refusedEverywhere(message string) OutputMatchers {
	return OutputMatchers{
		GenesisAddSecrets: refused(message),
		GenesisCheck:      refused(message),
		GenesisManifest:   refused(message),
	}
}

var _ = Describe("JuiceFS Kit", func() {

	// The base deployment reads the object store from the RustFS deployment
	// of the same environment, and keeps the metadata in a bundled PostgreSQL.
	Describe("standalone", func() {
		Test(Environment{Name: "base", CloudConfig: "aws", CPI: "aws", Exodus: "base"})
		Test(Environment{Name: "single-ip", CloudConfig: "aws", CPI: "aws", Exodus: "single-ip"})
	})

	// Each feature merges on its own, and all of them merge together.
	Describe("features", func() {
		Test(Environment{Name: "external-meta", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta"})
		Test(Environment{Name: "external-s3", CloudConfig: "aws", CPI: "aws"})
		Test(Environment{Name: "external-both", CloudConfig: "aws", CPI: "aws"})
		Test(Environment{Name: "webdav", CloudConfig: "aws", CPI: "aws", Exodus: "webdav"})
		Test(Environment{Name: "mount", CloudConfig: "aws", CPI: "aws", Exodus: "mount"})
		Test(Environment{Name: "encryption", CloudConfig: "aws", CPI: "aws", Exodus: "encryption"})
		Test(Environment{Name: "metrics-backup", CloudConfig: "aws", CPI: "aws", Exodus: "metrics-backup"})
		Test(Environment{Name: "route-registrar", CloudConfig: "aws", CPI: "aws", Exodus: "route-registrar"})
		Test(Environment{Name: "scale-small", CloudConfig: "aws-scale", CPI: "aws", Exodus: "scale-small"})
		Test(Environment{Name: "scale-medium", CloudConfig: "aws-scale", CPI: "aws", Exodus: "scale-medium"})
		Test(Environment{Name: "scale-large", CloudConfig: "aws-scale", CPI: "aws", Exodus: "scale-large"})
		Test(Environment{Name: "all-features", CloudConfig: "aws-scale", CPI: "aws", Exodus: "all-features"})
	})

	// A release that is not final yet deploys by overriding the pin in the
	// environment file, so the override has to merge over the kit's pin.
	Describe("dev release", func() {
		Test(Environment{Name: "dev-release", CloudConfig: "aws", CPI: "aws", Exodus: "dev-release"})
	})

	// Under ocfp the juicefs_ip, juicefs_ip_smoke, and juicefs_ip_postgres
	// reservations decide the addresses, and the network, VM type, and disk
	// type take the ocfp names.
	Describe("ocfp", func() {
		Test(Environment{Name: "ocfp-mgmt", CloudConfig: "aws-ocfp-mgmt", CPI: "aws", Exodus: "ocfp-mgmt"})
		Test(Environment{Name: "ocfp-external-meta", CloudConfig: "aws-ocfp-external-meta", CPI: "aws", Exodus: "ocfp-external-meta"})
		Test(Environment{Name: "ocfp-all-features", CloudConfig: "aws-ocfp-all-features", CPI: "aws", Exodus: "ocfp-all-features"})
	})

	// The cf-volume-service feature serves the volume to Cloud Foundry through
	// the broker and the shared juicefs_mount link, takes the CF API and its
	// admin credentials from the CF exodus data, and drops the S3 gateway.
	Describe("cf volume service", func() {
		Test(Environment{Name: "cf-volume-service", CloudConfig: "aws", CPI: "aws", Exodus: "cf-volume-service"})
		Test(Environment{Name: "cf-volume-service-params", CloudConfig: "aws", CPI: "aws", Exodus: "cf-volume-service-params"})
		Test(Environment{Name: "ocfp-cf-volume-service", CloudConfig: "aws-ocfp-cf-volume-service", CPI: "aws", Exodus: "ocfp-cf-volume-service"})
		Test(Environment{
			Name: "cf-volume-service-no-cf", CloudConfig: "aws", CPI: "aws", Exodus: "cf-volume-service-no-cf",
			OutputMatchers: OutputMatchers{
				GenesisCheck:    refused("no CF exodus data under cf-volume-service-no-cf/cf, so deploy CF first"),
				GenesisManifest: refused("cf-volume-service-no-cf/cf"),
			},
		})
		Test(Environment{
			Name: "cf-volume-service-cf-partial", CloudConfig: "aws", CPI: "aws", Exodus: "cf-volume-service-cf-partial",
			OutputMatchers: OutputMatchers{
				GenesisCheck:    refused("CF exodus data under cf-volume-service-cf-partial/cf is missing admin_username, admin_password, apps_domain"),
				GenesisManifest: refused("cf-volume-service-cf-partial/cf"),
			},
		})
		Test(Environment{
			Name: "cf-volume-service-webdav", CloudConfig: "aws", CPI: "aws", Exodus: "cf-volume-service-webdav",
			OutputMatchers: refusedEverywhere("so it cannot run with webdav"),
		})
		Test(Environment{
			Name: "cf-volume-service-route-registrar", CloudConfig: "aws", CPI: "aws", Exodus: "cf-volume-service-route-registrar",
			OutputMatchers: refusedEverywhere("so it cannot run with route-registrar"),
		})
	})

	// The resolute feature moves every stemcell to ubuntu-resolute and pins
	// the releases that compile there.
	Describe("resolute", func() {
		Test(Environment{Name: "resolute", CloudConfig: "aws", CPI: "aws", Exodus: "resolute"})
		Test(Environment{Name: "resolute-postgres-pin", CloudConfig: "aws", CPI: "aws", Exodus: "resolute-postgres-pin"})
		Test(Environment{
			Name: "resolute-wrong-stemcell-os", CloudConfig: "aws", CPI: "aws", Exodus: "resolute-wrong-stemcell-os",
			OutputMatchers: refusedEverywhere("stemcell os to"),
		})
		Test(Environment{
			Name: "resolute-stemcell-without-feature", CloudConfig: "aws", CPI: "aws", Exodus: "resolute-stemcell-without-feature",
			OutputMatchers: refusedEverywhere("Enable the feature and remove that parameter"),
		})
	})

	// Without external-s3, the object store comes from the RustFS deployment
	// of the same environment.  Until RustFS has deployed, the check says so.
	Describe("missing RustFS", func() {
		Test(Environment{
			Name: "no-rustfs", CloudConfig: "aws", CPI: "aws",
			OutputMatchers: OutputMatchers{
				GenesisCheck:    refused("no RustFS exodus data under no-rustfs/rustfs"),
				GenesisManifest: refused("no-rustfs/rustfs"),
			},
		})
	})

	// The external-meta feature takes the engine from params, and the check
	// hook says what is wrong with them, including the Vault key that
	// release 0.1.0 used.
	Describe("external metadata params", func() {
		Test(Environment{
			Name: "external-meta-no-params", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-no-params",
			OutputMatchers: OutputMatchers{
				GenesisCheck:    refused("metadata_type, metadata_host, metadata_database, metadata_user"),
				GenesisManifest: refused("params.metadata_type"),
			},
		})
		Test(Environment{
			Name: "external-meta-old-url", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-old-url",
			OutputMatchers: OutputMatchers{
				GenesisCheck: And(
					refused("still holds the metadata URL of release 0.1.0 at metadata:url"),
					MatchRegexp(`metadata_type:\s+postgres`),
					MatchRegexp(`metadata_host:\s+db\.example\.com`),
					MatchRegexp(`metadata_port:\s+5432`),
					MatchRegexp(`metadata_database:\s+juicefs`),
					MatchRegexp(`metadata_user:\s+juicefs`),
					MatchRegexp(`metadata_options:\s+sslmode=require`),
				),
				GenesisManifest: refused("params.metadata_type"),
			},
		})
		Test(Environment{
			Name: "external-meta-bad-port", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-bad-port",
			OutputMatchers: OutputMatchers{GenesisCheck: refused("metadata_port must be a number from 1 to 65535")},
		})
		Test(Environment{
			Name: "external-meta-bracketed-host", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-bracketed-host",
			OutputMatchers: OutputMatchers{GenesisCheck: refused("without brackets")},
		})
		Test(Environment{
			Name: "external-meta-password-option", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-password-option",
			OutputMatchers: OutputMatchers{GenesisCheck: refused("must not carry a password")},
		})
	})

	// The blueprint refuses combinations that cannot work, and says why.
	Describe("invalid combinations", func() {
		Test(Environment{
			Name: "scale-two", CloudConfig: "aws-scale", CPI: "aws", Exodus: "scale-two",
			OutputMatchers: refusedEverywhere("each set the VM size"),
		})
		Test(Environment{
			Name: "scale-with-ocfp", CloudConfig: "aws-scale-with-ocfp", CPI: "aws", Exodus: "scale-with-ocfp",
			OutputMatchers: refusedEverywhere("feature sets the VM and disk types"),
		})
		Test(Environment{
			Name: "ocfp-ip-param", CloudConfig: "aws-ocfp-ip-param", CPI: "aws", Exodus: "ocfp-ip-param",
			OutputMatchers: refusedEverywhere("takes the node addresses from the ocfp"),
		})
		Test(Environment{
			Name: "instances-two", CloudConfig: "aws", CPI: "aws", Exodus: "instances-two",
			OutputMatchers: refusedEverywhere("deploys one node"),
		})
		Test(Environment{
			Name: "external-meta-postgres-ip", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-postgres-ip",
			OutputMatchers: refusedEverywhere("drops the bundled PostgreSQL"),
		})
		Test(Environment{
			Name: "external-meta-postgres-version", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta-postgres-version",
			OutputMatchers: refusedEverywhere("drops the bundled PostgreSQL"),
		})
		Test(Environment{
			Name: "external-meta-redis", CloudConfig: "aws", CPI: "aws", Exodus: "external-meta",
			OutputMatchers: refusedEverywhere("supports PostgreSQL and MySQL metadata only"),
		})
		Test(Environment{
			Name: "mount-read-only", CloudConfig: "aws", CPI: "aws", Exodus: "mount",
			OutputMatchers: refusedEverywhere("has no read-only option"),
		})
		Test(Environment{
			Name: "external-s3-rustfs-env", CloudConfig: "aws", CPI: "aws",
			OutputMatchers: refusedEverywhere("takes the object store from Vault"),
		})
		Test(Environment{
			Name: "bad-ip", CloudConfig: "aws", CPI: "aws", Exodus: "bad-ip",
			OutputMatchers: refusedEverywhere("must be a single IP address"),
		})
	})
})
