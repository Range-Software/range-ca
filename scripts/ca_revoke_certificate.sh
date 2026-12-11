#!/bin/bash
#
# Revoke a certificate by its serial number and regenerate the CRL.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
certCommonName=
certSerial=
revokeReason=unspecified
useRoot=false
rootKeyPasswordFile=

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --serial=[STRING]                 Serial number in hex, as printed by
                                      'openssl x509 -noout -serial' or ca_list_certificates.sh

  optional

    --common-name=[STRING]            Common name; if given it must match the certificate
    --reason=[STRING]                 Revocation reason (default=$revokeReason; values=[unspecified
                                      keyCompromise affiliationChanged superseded cessationOfOperation])
    --root                            Revoke a certificate issued by the root CA (an intermediate CA)
    --root-key-password-file=[PATH]   Password file of an encrypted root CA key (with --root)
    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)                 caDir=$(param_value "$1") ;;
        --common-name=*)            certCommonName=$(param_value "$1") ;;
        --serial=*)                 certSerial=$(param_value "$1") ;;
        --reason=*)                 revokeReason=$(param_value "$1") ;;
        --root)                     useRoot=true ;;
        --root-key-password-file=*) rootKeyPasswordFile=$(param_value "$1") ;;
        --help | -h | -\?)          print_help; exit 0 ;;
        *)                          die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$certSerial" "Serial not specified"
case "$revokeReason" in
    unspecified|keyCompromise|affiliationChanged|superseded|cessationOfOperation) ;;
    *) die "Unknown revocation reason '$revokeReason'" ;;
esac

# Normalize serial: drop "serial=", "0x", colons and leading zeros; upper case.
normalize_serial()
{
    printf '%s' "$1" | sed 's/^serial=//; s/^0[xX]//; s/://g; s/^0*//' | tr 'a-f' 'A-F'
}
wantedSerial=$(normalize_serial "$certSerial")
[[ "$wantedSerial" =~ ^[0-9A-F]+$ ]] || die "Serial '$certSerial' is not a hexadecimal number"

ca_init_dirs "$caDir"
assert_ca_exists "$caDir"

caSubDir="$caIntermediateDir"
crlFile="$caIntermediateDir/crl/intermediate.crl.pem"
passin=()
if [ "$useRoot" = true ]
then
    caSubDir="$caRootDir"
    crlFile="$caRootDir/crl/ca.crl.pem"
    assert_root_key "$caRootDir" "$rootKeyPasswordFile" "to revoke an intermediate CA"
    if [ -n "$rootKeyPasswordFile" ]
    then
        passin=(-passin "file:$rootKeyPasswordFile")
    fi
fi

ca_lock "$caSubDir"

# Find the certificate in the CA database (index.txt: status, expiry, revocation, serial, file, subject).
indexStatus=
indexSerial=
while IFS=$'\t' read -r status expiry revocation serial file subject
do
    if [ "$(normalize_serial "$serial")" = "$wantedSerial" ]
    then
        indexStatus=$status
        indexSerial=$serial
        break
    fi
done < <(read_index "$caSubDir/index.txt")

assert_nonempty "$indexSerial" "No certificate with serial '$certSerial' in '$caSubDir/index.txt'"

certFile="$caSubDir/newcerts/$indexSerial.pem"
assert_file "$certFile" "Issued certificate copy not found"

foundCommonName=$(subject_field x509 "$certFile" commonName | head -n 1)
if [ -n "$certCommonName" ] && [ "$foundCommonName" != "$certCommonName" ]
then
    die "Certificate with serial '$indexSerial' has common name '$foundCommonName', not '$certCommonName'"
fi

if [ "$indexStatus" = "R" ]
then
    echo "Certificate '$foundCommonName' (serial $indexSerial) is already revoked"
else
    section "Revoke certificate '$foundCommonName' (serial $indexSerial, reason $revokeReason)"

    openssl ca -config "$caSubDir/openssl.cnf" -revoke "$certFile" -crl_reason "$revokeReason" \
        ${passin[@]+"${passin[@]}"} -batch \
        || die "Failed to revoke certificate"
fi

section "Regenerate CRL"

generate_crl "$caSubDir" "$crlFile" "$rootKeyPasswordFile"

note "CRL: $crlFile"
note "Range Cloud servers using this CA reject the certificate immediately; publish the CRL to other relying parties."
