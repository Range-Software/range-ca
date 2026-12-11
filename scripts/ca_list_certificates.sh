#!/bin/bash
#
# Show CA status and list certificates issued by the intermediate (default) or root CA.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
useRoot=false
filter=all

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  optional

    --status=[STRING]                 Show only certificates with this status
                                      (values=[all valid expired revoked], default=$filter)
    --root                            List certificates issued by the root CA
    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)        caDir=$(param_value "$1") ;;
        --status=*)        filter=$(param_value "$1") ;;
        --root)            useRoot=true ;;
        --help | -h | -\?) print_help; exit 0 ;;
        *)                 die "Unknown parameter '$1'" ;;
    esac
    shift
done

case "$filter" in
    all|valid|expired|revoked) ;;
    *) die "Unknown status '$filter'" ;;
esac

ca_init_dirs "$caDir"
assert_ca_exists "$caDir"

caSubDir="$caIntermediateDir"
[ "$useRoot" = false ] || caSubDir="$caRootDir"

# Convert index.txt time (YYMMDDHHMMSSZ or YYYYMMDDHHMMSSZ) to YYYYMMDDHHMMSS.
full_time()
{
    local _t="${1%Z}"
    if [ ${#_t} -eq 12 ]
    then
        if [ "${_t:0:2}" -lt 50 ]; then _t="20$_t"; else _t="19$_t"; fi
    fi
    printf '%s' "$_t"
}

# Format YYYYMMDDHHMMSS as YYYY-MM-DD HH:MM.
pretty_time()
{
    printf '%s-%s-%s %s:%s' "${1:0:4}" "${1:4:2}" "${1:6:2}" "${1:8:2}" "${1:10:2}"
}

now=$(date -u +%Y%m%d%H%M%S)

echo "CA directory: $caDir"
for cert in "$caRootDir/certs/ca.cert.pem" "$caIntermediateDir/certs/intermediate.cert.pem"
do
    if [ -f "$cert" ]
    then
        printf '  %-28s %s, expires %s\n' "$(basename "$cert"):" \
            "$(subject_field x509 "$cert" commonName | head -n 1)" \
            "$(openssl x509 -noout -enddate -in "$cert" | cut -d= -f2)"
    fi
done
for crl in "$caRootDir/crl/ca.crl.pem" "$caIntermediateDir/crl/intermediate.crl.pem"
do
    if [ -f "$crl" ]
    then
        printf '  %-28s next update %s\n' "$(basename "$crl"):" "$(openssl crl -noout -nextupdate -in "$crl" | cut -d= -f2)"
    else
        printf '  %-28s missing\n' "$(basename "$crl"):"
    fi
done
[ -f "$caRootDir/private/ca.key.pem" ] || echo "  Root CA key is offline"
echo

printf '%-8s %-42s %-17s %-17s %s\n' STATUS SERIAL EXPIRES REVOKED SUBJECT
total=0
while IFS=$'\t' read -r status expiry revocation serial file subject
do
    [ -n "$serial" ] || continue
    expiry=$(full_time "$expiry")
    case "$status" in
        R) state=revoked ;;
        *) if [[ "$expiry" < "$now" ]]; then state=expired; else state=valid; fi ;;
    esac
    [ "$filter" = all ] || [ "$filter" = "$state" ] || continue
    revoked=-
    if [ "$status" = R ]
    then
        revoked=$(pretty_time "$(full_time "${revocation%%,*}")")
    fi
    printf '%-8s %-42s %-17s %-17s %s\n' "$state" "$serial" "$(pretty_time "$expiry")" "$revoked" "$subject"
    total=$((total+1))
done < <(read_index "$caSubDir/index.txt")
echo
echo "$total certificate(s)"
