# Range - Certificate Authority

**Range CA** is a set of scripts around `openssl ca` to run a small private certificate authority:
a root CA, an intermediate CA that issues client and server certificates, revocation and CRLs.
It is used by Range Cloud for mutual TLS (client certificate) authentication.

Requirements: `bash` (3.2 or newer, so macOS works) and `openssl` (1.1.1 or newer; 3.x recommended).

All commands are available through one entry point, `scripts/range_ca.sh COMMAND [OPTION]...`,
or by calling the individual scripts. Every script prints its options with `--help`.

| Command              | Script                          | Purpose                                  |
|----------------------|---------------------------------|------------------------------------------|
| `init`               | `ca_setup.sh`                   | Create a new CA                          |
| `sign`               | `ca_sign_certificate.sh`        | Sign a certificate signing request (CSR) |
| `create`             | `ca_create_signed_certificate.sh` | Create a key and a signed certificate  |
| `revoke`             | `ca_revoke_certificate.sh`      | Revoke a certificate                     |
| `crl`                | `ca_generate_crl.sh`            | Generate a CRL                           |
| `verify`             | `ca_verify_certificate.sh`      | Verify a certificate (chain and CRL)     |
| `list`, `status`     | `ca_list_certificates.sh`       | Show CA status and issued certificates   |
| `renew-intermediate` | `ca_renew_intermediate_ca.sh`   | Renew the intermediate CA certificate    |
| `cleanup`            | `ca_cleanup.sh`                 | Remove the CA                            |

Scripts other than `init` work on the CA they are installed in (`ca_setup.sh` copies them to
`<ca-dir>/scripts`); use `--ca-dir` to work on another one.

## Set up the CA

```
./scripts/range_ca.sh init \
    --ca-dir="/path/to/your/range-ca" \
    --country="<iso-country-code>" \
    --state="<state>" \
    --location="<location>" \
    --organization="<organization>" \
    --organization-unit="<organization-unit>" \
    --common-name="your-domain.com" \
    --email=admin@your-domain.com \
    [--root-key-password-file=/path/to/root.pass] \
    [--crl-url=https://your-domain.com/crl/intermediate.crl.pem]
```

This creates the root CA ("your-domain.com Root CA", 20 years), the intermediate CA
("your-domain.com Intermediate CA", 10 years), the CA chain
`intermediateCA/certs/ca-chain.cert.pem` and initial CRLs. If setup fails, nothing is left behind.

* `--root-key-password-file` encrypts the root CA key (AES-256). Recommended. The file is then
  needed for everything that uses the root key: renewing or revoking the intermediate CA and
  generating the root CRL. It is not needed for day-to-day signing.
* `--crl-url` adds a CRL distribution point to every issued certificate. Publish
  `intermediateCA/crl/intermediate.crl.pem` at that URL and regenerate it regularly.
* `--key-type=ec` uses ECDSA P-256 CA keys instead of RSA 4096.

The intermediate CA key is not encrypted, so that certificates can be signed without interaction
(Range Cloud signs client CSRs through its `csr` process). Both CA directories are created
accessible only by their owner.

## Issue certificates

Sign a CSR:

```
./scripts/range_ca.sh sign \
    --csr="/path/to/input_file.csr" \
    --cert="/path/to/output_file.crt" \
    --extension=client_cert|server_cert \
    [--days=N] [--san="DNS:host.example.com,IP:10.0.0.1"] [--match-subject]
```

Or generate a key and a certificate in one step (the CA keeps no copy of the key):

```
./scripts/range_ca.sh create \
    --key=/path/to/key.pem --cert=/path/to/cert.pem --extension=server_cert \
    --country=US --state=TX --location=Houston --organization="My Org" --organization-unit=Cloud \
    --common-name=cloud.example.com [--password-file=/path/to/key.pass] [--key-type=ec]
```

### Certificate profiles

Only the extensions of the selected profile end up in the certificate. Extensions requested in a
CSR are ignored (a CSR cannot ask for `CA:TRUE`), except subject alternative names of
`server_cert`, which may only be DNS names or IP addresses.

| Profile       | Validity | Key usage                                                   | Extended key usage | Subject alternative name                  |
|---------------|----------|-------------------------------------------------------------|--------------------|-------------------------------------------|
| `server_cert` | 365 days | digitalSignature (+ keyEncipherment for RSA keys)           | serverAuth         | `--san`, else from CSR, else common name  |
| `client_cert` | 180 days | digitalSignature                                            | clientAuth         | none                                      |

All certificates get a random 160-bit serial number, subject and authority key identifiers and,
if configured, a CRL distribution point.

Common names may contain only letters, digits, `@`, `.`, `_` and `-` (1-64 characters) and a CSR
must contain exactly one. With `--match-subject` the country and organization of the CSR must
match the CA.

Signing, revocation and CRL generation take a lock on the CA, so they can run concurrently
(e.g. several clients requesting certificates at the same time).

## Verify, list, revoke

```
./scripts/range_ca.sh verify --cert="/path/to/input_file.crt"
./scripts/range_ca.sh list [--status=valid|expired|revoked]
./scripts/range_ca.sh revoke --serial=<serial> [--common-name=<cn>] [--reason=keyCompromise]
```

`verify` checks the certificate against the CA chain and the current intermediate CRL and does not
modify the CA. `list` shows CA and CRL expiry dates and all issued certificates with their serial
numbers. `revoke` takes the serial as printed by `list` or `openssl x509 -noout -serial` (colons
and lower case are accepted), marks the certificate revoked and regenerates the CRL.

Range Cloud servers read the CA database (`intermediateCA/index.txt`) and reject revoked client
certificates immediately. Other relying parties need the published CRL.

## CRLs

```
./scripts/range_ca.sh crl [--crl=/path/to/copy.pem]
./scripts/range_ca.sh crl --root --root-key-password-file=/path/to/root.pass
```

The intermediate CRL (`intermediateCA/crl/intermediate.crl.pem`) is valid for 30 days and the root
CRL (`rootCA/crl/ca.crl.pem`) for 365 days. If you publish them, regenerate them from cron, e.g.
weekly: `0 3 * * 0 /path/to/range-ca/scripts/range_ca.sh crl`.

## Renew the intermediate CA

```
./scripts/range_ca.sh renew-intermediate --root-key-password-file=/path/to/root.pass [--new-key]
```

By default the intermediate key and subject are kept, so certificates issued so far stay valid with
the new chain. With `--new-key` all certificates must be re-issued. In both cases distribute the new
`ca-chain.cert.pem`. `list` shows when the intermediate CA expires.

## Encrypting an existing root CA key

A CA created without `--root-key-password-file` (or by an older version) has an unencrypted root
key. Encrypt it in place; the root certificate does not change, so nothing has to be re-issued:

```
cd /path/to/range-ca/rootCA/private
openssl pkey -in ca.key.pem -aes256 -passout file:/path/to/root.pass -out ca.key.enc.pem
chmod 400 ca.key.enc.pem && mv -f ca.key.enc.pem ca.key.pem
```

Then pass `--root-key-password-file=/path/to/root.pass` to `crl --root`, `revoke --root` and
`renew-intermediate`.

## Keeping the root CA offline

The root CA key is only needed to create, renew or revoke the intermediate CA and to generate the
root CRL. After setup it can be moved to offline storage (e.g. an encrypted USB drive):

```
mv /path/to/range-ca/rootCA/private/ca.key.pem /media/offline/range-ca-root.key.pem
```

Signing, revoking client and server certificates and the intermediate CRL keep working. Copy the
key back temporarily for the operations above; the scripts report when it is missing.

## Security notes

* Anyone who can read `intermediateCA/private/intermediate.key.pem` can issue certificates that
  Range Cloud accepts. Keep the CA directory owned by the account running Range Cloud and do not
  share it.
* Back up the whole CA directory (both keys and `index.txt`); losing the database means losing the
  ability to revoke what was issued.
* Key passwords are passed to `openssl` through files, never on the command line. The
  `--password` option of `create` is kept for compatibility, but `--password-file` is preferred.

## Tests

```
./tests/test_range_ca.sh [--keep]
```

Runs setup, issuing, concurrent signing, revocation, CRLs, renewal and cleanup in a temporary
directory. Lint with `shellcheck -x scripts/*.sh tests/*.sh` (see `.shellcheckrc`).

## Directory and file structure

* **certs** - CA certificates, the CA chain (`ca-chain.cert.pem`) and a copy of every issued
  certificate named `<common-name>.<serial>.cert.pem`.
* **csr** - Copy of every signed CSR named `<common-name>.<serial>.csr.pem`.
* **crl** - Certificate revocation lists.
* **newcerts** - Every issued certificate named `<serial>.pem` (maintained by OpenSSL).
* **private** - CA private keys.
* **index.txt** - Certificate database (status, expiry, revocation date, serial, subject).
* **crlnumber** - Number of the next CRL.
* **serial** - Not used for new certificates (serials are random).
* **crl_url** - CRL distribution point added to issued certificates (only with `--crl-url`).
* **.lock** - Present while a script modifies the CA.

```
range-ca/
├── conf
│   ├── openssl_intermediate.cnf
│   └── openssl_root.cnf
├── intermediateCA
│   ├── certs
│   │   ├── ca-chain.cert.pem
│   │   ├── intermediate.cert.pem
│   │   └── <common-name>.<serial>.cert.pem
│   ├── crl
│   │   └── intermediate.crl.pem
│   ├── crlnumber
│   ├── csr
│   ├── index.txt
│   ├── newcerts
│   ├── openssl.cnf
│   ├── private
│   │   └── intermediate.key.pem
│   └── serial
├── rootCA
│   ├── certs
│   │   └── ca.cert.pem
│   ├── crl
│   │   └── ca.crl.pem
│   ├── crlnumber
│   ├── csr
│   ├── index.txt
│   ├── newcerts
│   ├── openssl.cnf
│   ├── private
│   │   └── ca.key.pem
│   └── serial
├── scripts
└── tests
```

CA directories created by older versions keep working: end-entity profiles are generated by the
scripts and do not depend on the CA's `openssl.cnf`.

_Originally based on instructions from: https://www.golinuxcloud.com/openssl-create-certificate-chain-linux/_
