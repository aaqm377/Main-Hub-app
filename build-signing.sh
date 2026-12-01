#!/bin/bash

main_hub_signing_identity() {
    if [[ -n "${MAIN_HUB_SIGNING_IDENTITY:-}" ]]; then
        printf '%s\n' "$MAIN_HUB_SIGNING_IDENTITY"
        return
    fi

    local configured identities listing
    configured="$(/usr/bin/defaults read org.dunloplab.mainhub.build SigningIdentity 2>/dev/null || true)"
    if [[ -n "$configured" ]]; then
        printf '%s\n' "$configured"
        return
    fi

    listing="$(/usr/bin/security find-identity -v -p codesigning)" || return
    identities="$(printf '%s\n' "$listing" | awk '/"Apple Development:/ {print $2}')"
    if [[ "$identities" == *$'\n'* ]]; then
        printf '%s\n' 'Multiple Apple Development identities found. Set MAIN_HUB_SIGNING_IDENTITY to the chosen identity hash.' >&2
        return 1
    fi
    if [[ -z "$identities" ]]; then
        printf '%s\n' 'No Apple Development identity found. Signing ad hoc for this build.' >&2
        identities=-
    fi
    printf '%s\n' "$identities"
}
