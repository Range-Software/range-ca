#!/bin/bash
#
# Generate a key pair and a certificate signed by the intermediate CA in one step.
# The private key is written only to --key; the CA keeps no copy of it.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)

outKeyFile=
outCertFile=
keyPassword=
keyPasswordFile=
keyType=$RANGE_CA_DEFAULT_KEY_TYPE
keySize=$RANGE_CA_DEFAULT_KEY_SIZE

certCountry=
certState=
certLocation=
certOrganization=
certOrganizationUnit=
certCommonName=
certEmail=
certExtension=
certDays=
subjectAltNames=

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --key=[PATH]                      Path to file in which key will be stored
    --cert=[PATH]                     Path to file in which signed certificate will be stored
    --extension=[STRING]              Certificate profile (values=[$RANGE_CA_EXTENSIONS])

    --country=[STRING]                Country (2-letter ISO 3166 code)
    --state=[STRING]                  State
    --location=[STRING]               Location
    --organization=[STRING]           Organization
    --organization-unit=[STRING]      Organization unit
    --common-name=[STRING]            Common name

  optional

    --email=[STRING]                  E-mail address (not included in the issued certificate)
    --password-file=[PATH]            Encrypt the key with password read from this file
    --password=[STRING]               Encrypt the key with this password (visible in the process
                                      list, prefer --password-file)
    --key-type=[rsa|ec]               Key type (default=$keyType)
    --key-size=[NUMBER]               RSA key size in bits (default=$keySize)
    --days=[NUMBER]                   Certificate validity in days
    --san=[LIST]                      Subject alternative names for server_cert (see ca_sign_certificate.sh)
    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)            caDir=$(param_value "$1") ;;
        --extension=*)         certExtension=$(param_value "$1") ;;
        --key=*)               outKeyFile=$(param_value "$1") ;;
        --cert=*)              outCertFile=$(param_value "$1") ;;
        --password=*)          keyPassword=$(param_value "$1") ;;
        --password-file=*)     keyPasswordFile=$(param_value "$1") ;;
        --key-type=*)          keyType=$(param_value "$1") ;;
        --key-size=*)          keySize=$(param_value "$1") ;;
        --days=*)              certDays=$(param_value "$1") ;;
        --san=*)               subjectAltNames=$(param_value "$1") ;;
        --country=*)           certCountry=$(param_value "$1") ;;
        --state=*)             certState=$(param_value "$1") ;;
        --location=*)          certLocation=$(param_value "$1") ;;
        --organization=*)      certOrganization=$(param_value "$1") ;;
        --organization-unit=*) certOrganizationUnit=$(param_value "$1") ;;
        --common-name=*)       certCommonName=$(param_value "$1") ;;
        --email=*)             certEmail=$(param_value "$1") ;;
        --help | -h | -\?)     print_help; exit 0 ;;
        *)                     die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$outKeyFile" "Key file not specified (output)"
assert_nonempty "$outCertFile" "Signed certificate file not specified (output)"
assert_nonempty "$certExtension" "Certificate extension not specified"
assert_extension "$certExtension"
assert_nonempty "$certCountry" "Country not specified"
assert_country "$certCountry"
assert_nonempty "$certState" "State not specified"
assert_nonempty "$certLocation" "Location not specified"
assert_nonempty "$certOrganization" "Organization not specified"
assert_nonempty "$certOrganizationUnit" "Organization unit not specified"
assert_nonempty "$certCommonName" "Common name not specified"
assert_common_name "$certCommonName"
assert_key_type "$keyType"
[ ! -e "$outKeyFile" ] || die "Key file '$outKeyFile' already exists"
[ -z "$keyPassword" ] || [ -z "$keyPasswordFile" ] || die "Use either --password or --password-file"

if [ -n "$keyPassword" ]
then
    temp_file keyPasswordFile
    printf '%s' "$keyPassword" > "$keyPasswordFile"
elif [ -n "$keyPasswordFile" ]
then
    assert_file "$keyPasswordFile" "Key password file not found"
fi

passin=()
if [ -n "$keyPasswordFile" ] && [ -s "$keyPasswordFile" ]
then
    passin=(-passin "file:$keyPasswordFile")
fi

subject=$(build_subject "$certCountry" "$certState" "$certLocation" "$certOrganization" "$certOrganizationUnit" "$certCommonName" "$certEmail")
temp_file csrFile

# Remove the key if anything below fails.
keyDone=no
on_exit '[ "$keyDone" = yes ] || rm -f "$outKeyFile"'

section "Generate key"

generate_key "$keyType" "$keySize" "$outKeyFile" "$keyPasswordFile"

section "Create certificate signing request (CSR)"

openssl req -key "$outKeyFile" ${passin[@]+"${passin[@]}"} -new -sha256 -subj "$subject" -utf8 -out "$csrFile" \
    || die "Failed to create certificate signing request (CSR)"

signArgs=(--ca-dir="$caDir" --extension="$certExtension" --csr="$csrFile" --cert="$outCertFile")
[ -z "$certDays" ] || signArgs+=(--days="$certDays")
[ -z "$subjectAltNames" ] || signArgs+=(--san="$subjectAltNames")

"$myPath/ca_sign_certificate.sh" "${signArgs[@]}" || die "Failed to sign the CSR with the intermediate CA key"

keyDone=yes

note "Key: $outKeyFile"
note "Certificate: $outCertFile"
