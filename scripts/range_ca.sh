#!/bin/bash
#
# Single entry point for Range CA scripts.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)

print_help()
{
cat <<End-of-help
Usage: $myName.sh COMMAND [OPTION]...

  Commands

    init                 Create a new CA                      (ca_setup.sh)
    sign                 Sign a certificate signing request   (ca_sign_certificate.sh)
    create               Create key and signed certificate    (ca_create_signed_certificate.sh)
    revoke               Revoke a certificate                 (ca_revoke_certificate.sh)
    crl                  Generate CRL                         (ca_generate_crl.sh)
    verify               Verify a certificate                 (ca_verify_certificate.sh)
    list, status         Show CA status and certificates      (ca_list_certificates.sh)
    renew-intermediate   Renew the intermediate CA            (ca_renew_intermediate_ca.sh)
    cleanup              Remove the CA                        (ca_cleanup.sh)

  Run '$myName.sh COMMAND --help' for options of a command.

End-of-help
}

[ $# -gt 0 ] || { print_help; exit 1; }

command=$1
shift

case "$command" in
    init)               script=ca_setup.sh ;;
    sign)               script=ca_sign_certificate.sh ;;
    create)             script=ca_create_signed_certificate.sh ;;
    revoke)             script=ca_revoke_certificate.sh ;;
    crl)                script=ca_generate_crl.sh ;;
    verify)             script=ca_verify_certificate.sh ;;
    list | status)      script=ca_list_certificates.sh ;;
    renew-intermediate) script=ca_renew_intermediate_ca.sh ;;
    cleanup)            script=ca_cleanup.sh ;;
    --help | -h | -\?)  print_help; exit 0 ;;
    *)                  echo "ERROR: Unknown command '$command'" >&2; print_help >&2; exit 1 ;;
esac

exec "$myPath/$script" "$@"
