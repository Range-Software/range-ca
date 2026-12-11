#!/bin/bash
#
# Create a new Range CA: root CA, intermediate CA and initial CRLs.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=
caCountry=
caState=
caLocation=
caOrganization=
caOrganizationUnit=
caCommonName=
caEmail=
rootKeyPasswordFile=
keyType=$RANGE_CA_DEFAULT_CA_KEY_TYPE
keySize=$RANGE_CA_DEFAULT_CA_KEY_SIZE
rootDays=$RANGE_CA_DEFAULT_ROOT_DAYS
intermediateDays=$RANGE_CA_DEFAULT_INTERMEDIATE_DAYS
crlUrl=

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --ca-dir=[PATH]                   Directory where whole CA directory structure will be created
    --country=[STRING]                Country (2-letter ISO 3166 code)
    --state=[STRING]                  State
    --location=[STRING]               Location
    --organization=[STRING]           Organization
    --organization-unit=[STRING]      Organization unit
    --common-name=[STRING]            Common name (" Root CA" and " Intermediate CA" are appended)
    --email=[STRING]                  E-mail address

  optional

    --root-key-password-file=[PATH]   Encrypt root CA key with password read from this file.
                                      The same file is then needed to renew the intermediate CA,
                                      to revoke it and to generate the root CRL.
    --key-type=[rsa|ec]               CA key type (default=$keyType)
    --key-size=[NUMBER]               CA RSA key size in bits (default=$keySize)
    --root-days=[NUMBER]              Root CA certificate validity in days (default=$rootDays)
    --intermediate-days=[NUMBER]      Intermediate CA certificate validity in days (default=$intermediateDays)
    --crl-url=[URL]                   URL where the intermediate CRL will be published; added to
                                      issued certificates as CRL distribution point

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)                 caDir=$(param_value "$1") ;;
        --country=*)                caCountry=$(param_value "$1") ;;
        --state=*)                  caState=$(param_value "$1") ;;
        --location=*)               caLocation=$(param_value "$1") ;;
        --organization=*)           caOrganization=$(param_value "$1") ;;
        --organization-unit=*)      caOrganizationUnit=$(param_value "$1") ;;
        --common-name=*)            caCommonName=$(param_value "$1") ;;
        --email=*)                  caEmail=$(param_value "$1") ;;
        --root-key-password-file=*) rootKeyPasswordFile=$(param_value "$1") ;;
        --key-type=*)               keyType=$(param_value "$1") ;;
        --key-size=*)               keySize=$(param_value "$1") ;;
        --root-days=*)              rootDays=$(param_value "$1") ;;
        --intermediate-days=*)      intermediateDays=$(param_value "$1") ;;
        --crl-url=*)                crlUrl=$(param_value "$1") ;;
        --help | -h | -\?)          print_help; exit 0 ;;
        *)                          die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$caDir" "CA directory not specified"
assert_nonempty "$caCountry" "Country not specified"
assert_country "$caCountry"
assert_nonempty "$caState" "State not specified"
assert_nonempty "$caLocation" "Location not specified"
assert_nonempty "$caOrganization" "Organization not specified"
assert_nonempty "$caOrganizationUnit" "Organization unit not specified"
assert_nonempty "$caCommonName" "Common name not specified"
assert_nonempty "$caEmail" "E-mail address not specified"
assert_key_type "$keyType"
assert_int "$keySize" "Invalid key size"
assert_int "$rootDays" "Invalid root CA validity"
assert_int "$intermediateDays" "Invalid intermediate CA validity"
if [ -n "$rootKeyPasswordFile" ]
then
    assert_file "$rootKeyPasswordFile" "Root key password file not found"
    [ -s "$rootKeyPasswordFile" ] || die "Root key password file '$rootKeyPasswordFile' is empty"
    rootKeyPasswordFile=$(cd "$(dirname "$rootKeyPasswordFile")" && pwd)/$(basename "$rootKeyPasswordFile")
fi
if [ -n "$crlUrl" ]
then
    [[ "$crlUrl" =~ ^https?://[^[:space:],\"]+$ ]] || die "CRL URL '$crlUrl' is not a valid http(s) URL"
fi

mkdir -p "$caDir" || die "Failed to create CA directory '$caDir'"
caDir=$(cd "$caDir" && pwd)
assert_config_safe "$caDir" "CA directory path"
ca_init_dirs "$caDir"
caScriptsDir="$caDir/scripts"

[ ! -e "$caRootDir" ] || die "CA root directory '$caRootDir' already exists. Cleanup first."
[ ! -e "$caIntermediateDir" ] || die "CA intermediate directory '$caIntermediateDir' already exists. Cleanup first."

# Remove partially created CA if anything below fails.
setupDone=no
on_exit '[ "$setupDone" = yes ] || { echo "Setup failed, removing partially created CA" >&2; chmod -R u+w "$caRootDir" "$caIntermediateDir" 2>/dev/null; rm -rf "$caRootDir" "$caIntermediateDir"; }'

section "Create OpenSSL CA directory structure"

for dir in "$caRootDir" "$caIntermediateDir"
do
    mkdir -p "$dir"/certs "$dir"/crl "$dir"/newcerts "$dir"/csr "$dir"/private
    chmod 700 "$dir" "$dir/private"
    openssl rand -hex 16 > "$dir/serial"
    echo 1000 > "$dir/crlnumber"
    : > "$dir/index.txt"
done
mkdir -p "$caScriptsDir"

section "Configure openssl.cnf for root and intermediate CA"

sedEscape()
{
    printf '%s' "$1" | sed 's/[&|\\]/\\&/g'
}

sed "s|<ca-dir>|$(sedEscape "$caRootDir")|g" "$myPath/../conf/openssl_root.cnf" > "$caRootDir/openssl.cnf"
sed "s|<ca-dir>|$(sedEscape "$caIntermediateDir")|g" "$myPath/../conf/openssl_intermediate.cnf" > "$caIntermediateDir/openssl.cnf"

if [ -n "$crlUrl" ]
then
    printf '%s\n' "$crlUrl" > "$caIntermediateDir/crl_url"
fi

if [ "$(cd "$myPath" && pwd -P)" != "$(cd "$caScriptsDir" && pwd -P)" ]
then
    section "Copy range-ca scripts"
    cp -v "$myPath/"*.sh "$caScriptsDir/"
fi

# Subject is stored next to the configuration so later scripts (renewal) can reuse it.
rootSubject=$(build_subject "$caCountry" "$caState" "$caLocation" "$caOrganization" "$caOrganizationUnit" "$caCommonName Root CA" "$caEmail")
intermediateSubject=$(build_subject "$caCountry" "$caState" "$caLocation" "$caOrganization" "$caOrganizationUnit" "$caCommonName Intermediate CA" "$caEmail")

passwordArgs=()
if [ -n "$rootKeyPasswordFile" ]
then
    passwordArgs=(--root-key-password-file="$rootKeyPasswordFile")
fi

section "Create root CA"

"$caScriptsDir/ca_create_root_ca.sh" \
    --ca-dir="$caDir" \
    --subject="$rootSubject" \
    --key-type="$keyType" \
    --key-size="$keySize" \
    --cert-days="$rootDays" \
    ${passwordArgs[@]+"${passwordArgs[@]}"} \
    || die "Failed to create root CA"

section "Create intermediate CA"

"$caScriptsDir/ca_create_intermediate_ca.sh" \
    --ca-dir="$caDir" \
    --subject="$intermediateSubject" \
    --key-type="$keyType" \
    --key-size="$keySize" \
    --cert-days="$intermediateDays" \
    ${passwordArgs[@]+"${passwordArgs[@]}"} \
    || die "Failed to create intermediate CA"

section "Generate initial CRLs"

"$caScriptsDir/ca_generate_crl.sh" --ca-dir="$caDir" --root ${passwordArgs[@]+"${passwordArgs[@]}"} \
    || die "Failed to generate root CRL"
"$caScriptsDir/ca_generate_crl.sh" --ca-dir="$caDir" \
    || die "Failed to generate intermediate CRL"

setupDone=yes

section "Range CA created in '$caDir'"

note "CA chain (distribute to clients and servers): $caIntermediateDir/certs/ca-chain.cert.pem"
note "The intermediate CA key is not encrypted, so that certificates can be signed without interaction."
note "Both CA directories are accessible only by their owner. Consider moving the root CA key"
note "'$caRootDir/private/ca.key.pem' offline. See README.md, section 'Keeping the root CA offline'."
