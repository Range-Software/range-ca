#!/bin/bash
#
# Generate the certificate revocation list (CRL) of the intermediate (default) or root CA.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
outCrlFile=
useRoot=false
rootKeyPasswordFile=

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  The CRL is stored in the CA (intermediateCA/crl/intermediate.crl.pem or rootCA/crl/ca.crl.pem).
  The intermediate CRL is valid for 30 days and the root CRL for 365 days: regenerate them
  regularly (e.g. from cron) if they are published.

  optional

    --crl=[PATH]                      Also copy the CRL to this file
    --root                            Generate CRL of the root CA
    --root-key-password-file=[PATH]   Password file of an encrypted root CA key (with --root)
    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)                 caDir=$(param_value "$1") ;;
        --crl=*)                    outCrlFile=$(param_value "$1") ;;
        --root)                     useRoot=true ;;
        --root-key-password-file=*) rootKeyPasswordFile=$(param_value "$1") ;;
        --help | -h | -\?)          print_help; exit 0 ;;
        *)                          die "Unknown parameter '$1'" ;;
    esac
    shift
done

ca_init_dirs "$caDir"
assert_ca_exists "$caDir"

caSubDir="$caIntermediateDir"
crlFile="$caIntermediateDir/crl/intermediate.crl.pem"
if [ "$useRoot" = true ]
then
    caSubDir="$caRootDir"
    crlFile="$caRootDir/crl/ca.crl.pem"
    assert_root_key "$caRootDir" "$rootKeyPasswordFile" "to generate the root CRL"
else
    rootKeyPasswordFile=
fi

ca_lock "$caSubDir"

section "Generate CRL"

generate_crl "$caSubDir" "$crlFile" "$rootKeyPasswordFile"

if [ -n "$outCrlFile" ]
then
    cp "$crlFile" "$outCrlFile" || die "Failed to copy CRL file"
fi

note "CRL: $crlFile ($(openssl crl -in "$crlFile" -noout -nextupdate))"
note "To view the CRL run 'openssl crl -noout -text -in \"$crlFile\"'"
