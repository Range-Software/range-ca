#!/bin/bash
#
# Sign a certificate signing request (CSR) with the intermediate CA key.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
inCsrFile=
outCertFile=
certExtension=
certDays=
subjectAltNames=
matchSubject=false

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --csr=[PATH]                      Path to certificate signing request (CSR) file
    --cert=[PATH]                     Path to file in which signed certificate will be stored
    --extension=[STRING]              Certificate profile (values=[$RANGE_CA_EXTENSIONS])

  optional

    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)
    --days=[NUMBER]                   Certificate validity in days
                                      (default: server_cert=$RANGE_CA_DEFAULT_SERVER_DAYS, client_cert=$RANGE_CA_DEFAULT_CLIENT_DAYS)
    --san=[LIST]                      Subject alternative names for server_cert, comma separated,
                                      e.g. "DNS:cloud.example.com,IP:10.0.0.1"
                                      (default: names in the CSR, otherwise the common name)
    --match-subject                   Require the country and organization of the CSR to match the CA

    --help, -h, -?                    Print this help and exit

  Only the extensions of the selected profile are added to the certificate; extensions requested
  in the CSR are ignored, except subject alternative names of server_cert (DNS and IP only).

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)        caDir=$(param_value "$1") ;;
        --csr=*)           inCsrFile=$(param_value "$1") ;;
        --cert=*)          outCertFile=$(param_value "$1") ;;
        --extension=*)     certExtension=$(param_value "$1") ;;
        --days=*)          certDays=$(param_value "$1") ;;
        --san=*)           subjectAltNames=$(param_value "$1") ;;
        --match-subject)   matchSubject=true ;;
        --help | -h | -\?) print_help; exit 0 ;;
        *)                 die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$inCsrFile" "CSR file not specified (input)"
assert_nonempty "$outCertFile" "Signed certificate file not specified (output)"
assert_nonempty "$certExtension" "Certificate extension not specified"
assert_extension "$certExtension"
assert_file "$inCsrFile" "CSR file not found"

if [ -z "$certDays" ]
then
    case "$certExtension" in
        server_cert) certDays=$RANGE_CA_DEFAULT_SERVER_DAYS ;;
        *)           certDays=$RANGE_CA_DEFAULT_CLIENT_DAYS ;;
    esac
fi
assert_int "$certDays" "Invalid certificate validity"

ca_init_dirs "$caDir"
assert_ca_exists "$caDir"

openssl req -in "$inCsrFile" -noout -verify 2>/dev/null || die "CSR '$inCsrFile' is not valid or its signature does not verify"

certCommonName=$(common_name req "$inCsrFile")

if [ "$matchSubject" = true ]
then
    for field in countryName organizationName
    do
        csrValue=$(subject_field req "$inCsrFile" "$field")
        caValue=$(subject_field x509 "$caIntermediateDir/certs/intermediate.cert.pem" "$field")
        [ "$csrValue" = "$caValue" ] || die "CSR $field '$csrValue' does not match CA $field '$caValue'"
    done
fi

if [ "$certExtension" = "server_cert" ]
then
    if [ -z "$subjectAltNames" ]
    then
        subjectAltNames=$(csr_subject_alt_names "$inCsrFile")
    fi
    if [ -z "$subjectAltNames" ]
    then
        subjectAltNames=$(default_subject_alt_names "$certCommonName")
    fi
    assert_subject_alt_names "$subjectAltNames"
elif [ -n "$subjectAltNames" ]
then
    die "--san is only supported with server_cert"
fi

crlUrl=
if [ -f "$caIntermediateDir/crl_url" ]
then
    crlUrl=$(head -n 1 "$caIntermediateDir/crl_url")
fi

temp_file extFile
write_extensions "$extFile" "$certExtension" "$(csr_key_algorithm "$inCsrFile")" "$subjectAltNames" "$crlUrl"

temp_file newCertFile

ca_lock "$caIntermediateDir"

section "Sign the CSR of '$certCommonName' with the intermediate CA key ($certExtension, $certDays days)"

openssl ca -config "$caIntermediateDir/openssl.cnf" -extfile "$extFile" -extensions "$certExtension" \
    -days "$certDays" -notext -md sha256 -rand_serial -in "$inCsrFile" -out "$newCertFile" -batch \
    || die "Failed to sign the CSR with the intermediate CA key"

certSerial=$(openssl x509 -in "$newCertFile" -noout -serial | sed 's/^serial=//')

# Archive CSR and certificate under the CA (every certificate is also in newcerts/<serial>.pem).
cp "$inCsrFile" "$caIntermediateDir/csr/$certCommonName.$certSerial.csr.pem"
cp "$newCertFile" "$caIntermediateDir/certs/$certCommonName.$certSerial.cert.pem"
chmod 444 "$caIntermediateDir/certs/$certCommonName.$certSerial.cert.pem"

# Write output through a temporary file so a failure never leaves a truncated certificate.
outTmpFile="$outCertFile.tmp.$$"
if ! { cp "$newCertFile" "$outTmpFile" && chmod 644 "$outTmpFile" && mv -f "$outTmpFile" "$outCertFile"; }
then
    rm -f "$outTmpFile"
    die "Failed to write certificate '$outCertFile'"
fi

echo "Issued certificate: common name = $certCommonName, serial = $certSerial, valid until $(openssl x509 -noout -enddate -in "$outCertFile" | cut -d= -f2)"
note "To view the certificate run 'openssl x509 -noout -text -in \"$outCertFile\"'"
note "To revoke the certificate run '$myPath/ca_revoke_certificate.sh --serial=$certSerial'"
