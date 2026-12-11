#!/bin/bash
#
# Remove the CA (root and intermediate CA directories). All keys and certificates are lost.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=
force=false

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --ca-dir=[PATH]                   Path to CA directory structure

  optional

    --force, -f                       Do not ask for confirmation

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)        caDir=$(param_value "$1") ;;
        --force | -f)      force=true ;;
        --help | -h | -\?) print_help; exit 0 ;;
        *)                 die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$caDir" "CA directory not specified"
[ -d "$caDir" ] || die "CA directory '$caDir' does not exist"
ca_init_dirs "$caDir"

if [ ! -e "$caRootDir" ] && [ ! -e "$caIntermediateDir" ]
then
    echo "Nothing to remove in '$caDir'"
    exit 0
fi

if [ "$force" = false ]
then
    [ -t 0 ] || die "Refusing to remove the CA without confirmation; use --force"
    printf "Remove CA in '%s'? All CA keys and certificates will be lost. [y/N] " "$caDir"
    read -r answer
    case "$answer" in
        y|Y|yes|YES) ;;
        *) echo "Aborted"; exit 1 ;;
    esac
fi

section "Remove OpenSSL CA directory structure"

for dir in "$caRootDir" "$caIntermediateDir"
do
    if [ -e "$dir" ]
    then
        chmod -R u+w "$dir" || die "Failed to make '$dir' writable"
        rm -rf "$dir" || die "Failed to remove '$dir'"
        echo "Removed '$dir'"
    fi
done
