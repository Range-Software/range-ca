#!/bin/bash
#
# Verify a certificate against the CA chain and the current intermediate CRL.
# Read-only: the CA is not modified.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
certFile=

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --cert=[PATH]                     Path to certificate file

  optional

    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)        caDir=$(param_value "$1") ;;
        --cert=*)          certFile=$(param_value "$1") ;;
        --help | -h | -\?) print_help; exit 0 ;;
        *)                 die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$certFile" "Certificate file not specified"
assert_file "$certFile" "Certificate file not found"
ca_init_dirs "$caDir"
assert_ca_exists "$caDir"

chainFile="$caIntermediateDir/certs/ca-chain.cert.pem"
crlFile="$caIntermediateDir/crl/intermediate.crl.pem"

section "Verify certificate"

if [ -f "$crlFile" ]
then
    if ! openssl verify -verbose -CAfile "$chainFile" -CRLfile "$crlFile" -crl_check "$certFile"
    then
        echo "Certificate is not valid. If the error above is about the CRL, regenerate it with ca_generate_crl.sh" >&2
        exit 1
    fi
else
    warn "No CRL '$crlFile', revocation is not checked. Generate it with ca_generate_crl.sh"
    openssl verify -verbose -CAfile "$chainFile" "$certFile" || die "Certificate is not valid"
fi
