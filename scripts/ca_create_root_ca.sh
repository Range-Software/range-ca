#!/bin/bash
#
# Generate the root CA key and self-signed certificate. Called by ca_setup.sh.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
subject=
keyType=$RANGE_CA_DEFAULT_CA_KEY_TYPE
keySize=$RANGE_CA_DEFAULT_CA_KEY_SIZE
certDays=$RANGE_CA_DEFAULT_ROOT_DAYS
rootKeyPasswordFile=

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --subject=[STRING]                Certificate subject (e.g. "/C=US/O=Org/CN=Org Root CA")

  optional

    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)
    --key-type=[rsa|ec]               Key type (default=$keyType)
    --key-size=[NUMBER]               RSA key size in bits (default=$keySize)
    --cert-days=[NUMBER]              Certificate validity in days (default=$certDays)
    --root-key-password-file=[PATH]   Encrypt the key with password read from this file

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)                 caDir=$(param_value "$1") ;;
        --subject=*)                subject=$(param_value "$1") ;;
        --key-type=*)               keyType=$(param_value "$1") ;;
        --key-size=*)               keySize=$(param_value "$1") ;;
        --cert-days=*)              certDays=$(param_value "$1") ;;
        --root-key-password-file=*) rootKeyPasswordFile=$(param_value "$1") ;;
        --help | -h | -\?)          print_help; exit 0 ;;
        *)                          die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$subject" "Subject not specified"
assert_int "$certDays" "Invalid root certificate validity"
ca_init_dirs "$caDir"
assert_file "$caRootDir/openssl.cnf" "Run ca_setup.sh first"

keyFile="$caRootDir/private/ca.key.pem"
certFile="$caRootDir/certs/ca.cert.pem"

[ ! -e "$keyFile" ] || die "Root CA key '$keyFile' already exists"

section "Generate the root CA key"

generate_key "$keyType" "$keySize" "$keyFile" "$rootKeyPasswordFile"

section "Create the root CA certificate"

passin=()
if [ -n "$rootKeyPasswordFile" ]
then
    passin=(-passin "file:$rootKeyPasswordFile")
fi

openssl req -config "$caRootDir/openssl.cnf" -key "$keyFile" ${passin[@]+"${passin[@]}"} \
    -new -x509 -days "$certDays" -sha256 -extensions v3_ca -subj "$subject" -utf8 -out "$certFile" \
    || die "Failed to create root CA certificate"
chmod 444 "$certFile"

note "To view the root CA certificate run 'openssl x509 -noout -text -in \"$certFile\"'"
