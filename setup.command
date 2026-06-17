#!/bin/zsh
# Created 02/05/24; NRJA
################################################################################################
# License Information
################################################################################################
#
# Copyright 2026 Iru, Inc.
#
# Permission is hereby granted, free of charge, to any person obtaining a copy of this
# software and associated documentation files (the "Software"), to deal in the Software
# without restriction, including without limitation the rights to use, copy, modify, merge,
# publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons
# to whom the Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all copies or
# substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
# INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
# PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE
# FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
# OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
# DEALINGS IN THE SOFTWARE.
#
################################################################################################

#############################
######### ARGUMENTS #########
#############################

# Provide arg support to only set config file
zparseopts -D -E -a opts h -help c -config m -map r -reset
# Set args for help and show message
# shellcheck disable=SC2154
if (( ${opts[(I)(-h|--help)]} )); then
    /bin/cat <<EOF
Usage: ./setup.command [-h/--help|-c/--config|-m/--map|-r/--reset]

Conducts prechecks to ensure all required dependencies are available prior to runtime.
Once confirmed, reads and prompts to populate values in config.json if any are invalid.

Options:
-h, --help                       Show this help message and exit
-c, --config                     Configure config.json with required values for runtime (don't store secrets)
-m, --map                        Populate to CSV usable values for recipe_map.json
-r, --reset                      Prompts to overwrite any configurable variable
EOF
    exit 0
fi

##############################
########## VARIABLES #########
##############################

# Get username
user=$(/usr/bin/stat -f%Su /dev/console)

# Get local dir name
dir=$(dirname ${ZSH_ARGZERO})
# Assign full path
abs_dir=$(realpath ${dir})
# Hardcoded filename for configs
config_name="config.json"
# Hardcoded filename for configs
config_file="${abs_dir}/${config_name}"
# Hardcoded filename for the tracked config template
config_example_name="config.example.json"
# Full path to the tracked config template
config_example_file="${abs_dir}/${config_example_name}"
# True only when config.json is seeded from the template this run (fresh setup)
config_bootstrapped=false

# RE matching for Iru API URL
iru_api_re='^[A-Za-z0-9]+\.api(\.eu)?\.(iru\.com|kandji\.io)$'
# xdigit is an RE pattern match for valid hex chars
iota_token_re='[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}'
slack_webhook_re='https://hooks.slack.com/services/[[:alnum:]]{9,11}/[[:alnum:]]{11}/[[:alnum:]]{24}'

# Get login keychain for user
user_keychain_path=$(security login-keychain | xargs)

# AutoPkg download/shasum variables
autopkg_latest_url="https://api.github.com/repos/autopkg/autopkg/releases/latest"
autopkg_pinned_pkg="https://github.com/autopkg/autopkg/releases/download/v2.9.0/autopkg-2.9.0.pkg"
autopkg_pinned_shasum="b858161c4fe20429127a0429cdf1e6e1e2cca66b1b5ec2f81a2b98933b0a66f2" # pragma: allowlist secret
autopkg_temp_dl="/tmp/autopkg.pkg"

##############################
########## FUNCTIONS #########
##############################

##############################################
# Formats provided text with ###s to create
# section bodies + headers/footers
##############################################
function format_stdout() {
    body=${1}
    # Formats provided str with #s to create a header
    hashed_body="####### ${body} #######"
    # shellcheck disable=SC2051
    hashed_header_footer=$(printf '#%.0s' {1..$#hashed_body})
    echo "\n\n${hashed_header_footer}\n${hashed_body}\n${hashed_header_footer}\n"
}

##############################################
# Creates config.json from the tracked template
# when absent (fresh clone / first run)
# Globals:
#  config_file
#  config_name
#  config_example_file
#  config_example_name
# Outputs:
#  Writes config.json; exits 1 if no template
##############################################
function bootstrap_config() {
    [[ -f "${config_file}" ]] && return
    if [[ ! -f "${config_example_file}" ]]; then
        echo "$(date +'%r') : CRITICAL: ${config_name} missing and no ${config_example_name} to seed from!"
        exit 1
    fi
    /bin/cp "${config_example_file}" "${config_file}"
    config_bootstrapped=true
    echo "$(date +'%r') : Created ${config_name} from ${config_example_name}"
}

##############################################
# Idempotently renames a legacy top-level
# `kandji` block to `iota`, preserving values
# Runs only when `kandji` exists and `iota`
# does not; never rewrites any value
# Globals:
#  config_file
# Outputs:
#  Rewrites config.json block key in place
##############################################
function migrate_legacy_config_block() {
    # Already migrated; nothing to do (warn if a stale legacy block lingers alongside)
    if plutil -extract iota json -o - "${config_file}" >/dev/null 2>&1; then
        if plutil -extract kandji json -o - "${config_file}" >/dev/null 2>&1; then
            echo "$(date +'%r') : WARNING: Found both 'iota' and legacy 'kandji' blocks; keeping 'iota'. The stale 'kandji' block can be removed manually."
        fi
        return
    fi
    # Extract legacy block; nothing to migrate if absent
    local legacy_block
    legacy_block=$(plutil -extract kandji json -o - "${config_file}" 2>/dev/null) || return
    plutil -insert iota -json "${legacy_block}" -r "${config_file}"
    plutil -remove kandji -r "${config_file}"
    echo "$(date +'%r') : Migrated legacy 'kandji' config block to 'iota' (values preserved)"
}

##############################################
# Reads in config.json and assigns values
# to global vars; if any are undefined,
# prompts user to populate interactively
# Calls prechecks to validate config
# Globals:
#  config_file
# Assigns:
#  iru_api
#  iota_token_name
#  env_store
#  keychain_store
#  slack_enabled
#  slack_token_name
##############################################
function read_config() {
    # Read in configs and assign to vars
    iru_api=$(plutil -extract iota.api_url raw -o - "${config_file}")
    iota_token_name=$(plutil -extract iota.token_name raw -o - "${config_file}")
    # Ensure at least one enabled keystore val
    env_store=$(plutil -extract token_keystore.environment raw -o - "${config_file}")
    keychain_store=$(plutil -extract token_keystore.keychain raw -o - "${config_file}")
    # Check if Slack enabled and read in webhook name
    slack_enabled=$(plutil -extract slack.enabled raw -o - "${config_file}")
    slack_token_name=$(plutil -extract slack.webhook_name raw -o - "${config_file}")
    use_recipe_map=$(plutil -extract use_recipe_map raw -o - "${config_file}")
}


##############################################
# Prompts interactively to reset existing
# values in config.json as well as stored
# secrets; once value is reset, marked True so
# as to not prompt indefinitely
##############################################
function reset_values() {
    echo "\n$(date +'%r') : Running setup to reset existing values"
    if ! ${reset_iru_url}; then
        reset_iru_url=true
        set_iru_api_url
    fi
    if ! ${reset_keystore}; then
        reset_keystore=true
        set_keystore
    fi
    # Re-read config to update vars
    read_config
    if [[ -n ${iota_token_name} ]]; then
        if ! ${reset_iota_token}; then
            token_type="IOTA"
            prompt_store_secret
        fi
    else
        echo "$(date +'%r') : IOTA token name not defined in config!"
        exit 1
    fi

    if [[ ${slack_enabled} == true ]]; then
        if ! ${reset_slack_token}; then
            token_type="Slack"
            prompt_store_secret
        fi
    fi
}


##############################################
# Conducts prechecks to ensure all required
# dependencies are available prior to runtime
# and that existing configs are valid
# If any are found to be invalid, prompts
# user to populate interactively
# Globals:
#  iru_api
#  iota_token_name
#  env_store
#  keychain_store
#  slack_enabled
#  slack_token_name
#  config_file
# Assigns:
#  token_type
##############################################
function prechecks() {

    # Flag when the URL is empty, still the template placeholder, or malformed. The placeholder
    # is structurally valid (matches iru_api_re), so it needs its own check; the regex-nomatch
    # clause catches anything else that doesn't fit the expected host format.
    if [[ -z ${iru_api} || $(grep "TENANT\.api" <<< ${iru_api}) || ! $(grep -E "${iru_api_re}" <<< ${iru_api}) ]]; then
        # A freshly seeded config legitimately holds the template placeholder, so only
        # flag a missing/invalid URL on an existing config; new setups go straight to the prompt
        if ! ${config_bootstrapped}; then
            echo "\n$(date +'%r') : A valid Iru API URL is not set in ${config_name} (found '${iru_api:-<not set>}')"
        fi
        set_iru_api_url
        # Re-read config to update var
        read_config
        # Re-run prechecks to validate change
        prechecks
        # Return to avoid duplicate prompts
        return
    fi

    if [[ ${env_store} != true && ${keychain_store} != true ]]; then
        echo "\n$(date +'%r') : WARNING: No keystore defined in config"
        set_keystore
        # Re-read config to update var
        read_config
        # Re-run prechecks to validate change
        prechecks
        # Return to avoid duplicate prompts
        return
    fi

    if [[ -n ${iota_token_name} ]]; then
        token_type="IOTA"
        prompt_store_secret
    else
        echo "$(date +'%r') : IOTA token name not defined in config!"
        exit 1
    fi

    if [[ ${slack_enabled} == true && -n ${slack_token_name} ]]; then
        token_type="Slack"
        prompt_store_secret
    fi

    if ! /usr/local/bin/autopkg version >/dev/null 2>&1 && [[ $(uname) == "Darwin" ]]; then
        echo
        if read -q "?No AutoPkg found! Download and install now? (recommended) (Y/N):"; then
            autopkg_dl_install
        fi
    fi

    if /usr/local/bin/autopkg version >/dev/null 2>&1 && [[ $(uname) == "Darwin" ]]; then
        if ! autopkg info com.iru.iota -q >/dev/null 2>&1; then
            echo "$(date +'%r') : IOTA not found in AutoPkg scope; adding now..."
            defaults write com.github.autopkg RECIPE_SEARCH_DIRS -array-add "${abs_dir}"
        fi
    fi
}

##############################################
# Identifies and DLs latest release of AutoPkg
# Validates shasum from known good value
# If shasums differ, DLs pinned version
# Will notify stdout about newer version
# Outputs:
#   Installs AutoPkg to disk
# Returns:
#   Success, else exit 1 and notify on error
##############################################
function autopkg_dl_install() {
    # Grab latest release of AutoPkg
    autopkg_pkg_dl=$(/usr/bin/curl -s -L "${autopkg_latest_url}" | /usr/bin/sed -n -e 's/^.*"browser_download_url": //p' |  /usr/bin/tr -d \")

    # Download it - retry up to 3 more times if it fails
    /usr/bin/curl -s -L --retry 3 "${autopkg_pkg_dl}" -o "${autopkg_temp_dl}"

    # Check that shasum matches latest
    # Could hardcode our pinned version, but want to be alerted for new versions
    if [[ ! $(/usr/bin/shasum -a 256 "${autopkg_temp_dl}" 2>/dev/null  | /usr/bin/awk '{print $1}') == ${autopkg_pinned_shasum} ]]; then
        echo "$(date +'%r') : WARNING: Shasum mismatch for AutoPkg download\nAttempted download from ${autopkg_pkg_dl}; may be a newer version?"
        echo "$(date +'%r') : INFO: Downloading AutoPkg from pinned URL ${autopkg_pinned_pkg}"

        # If we have a shasum mismatch, try downloading the known good package of our pinned version
        autopkg_pkg_dl=${autopkg_pinned_pkg}
        /bin/rm "${autopkg_temp_dl}"
        /usr/bin/curl -L "${autopkg_pkg_dl}" -o "${autopkg_temp_dl}"

        # Confirm shasum of pinned value
        if [[ ! $(/usr/bin/shasum -a 256 "${autopkg_temp_dl}" 2>/dev/null  | /usr/bin/awk '{print $1}') == ${autopkg_pinned_shasum} ]]; then
            echo "$(date +'%r') : CRITICAL: Shasum mismatch for AutoPkg download\nAttempted download from ${autopkg_pinned_pkg}, but shasum check failed!"
            exit 1
        fi
    fi

    echo "$(date +'%r') : AutoPkg download complete -- beginning install..."
    echo "$(date +'%r') : INFO: You may be sudo prompted to complete AutoPkg installation"

    # Install AutoPkg
    sudo /usr/sbin/installer -pkg "${autopkg_temp_dl}" -target / 2>/dev/null

    # Validate success
    exit_code=$?

    if [[ "${exit_code}" == 0 ]]; then
        echo "$(date +'%r') : Successfully installed AutoPkg"
    else
        echo "$(date +'%r') : ERROR: AutoPkg install failed with error code ${exit_code}"
        exit 1
    fi

    # Remove temp DL
    /bin/rm "${autopkg_temp_dl}"
}

##############################################
# Validates specified token type and assigns
# token_name to align with indicated type
# Globals:
#   token_type
# Assigns:
#   token_name
# Returns:
#   1 if assigned val token_type is invalid
##############################################
function assign_token_name() {
    case ${token_type} in
        "IOTA")
            token_name=${iota_token_name}
            secret_regex_pattern=${iota_token_re}
            reset_token="reset_iota_token"
            ;;
        "Slack")
            token_name=${slack_token_name}
            secret_regex_pattern=${slack_webhook_re}
            reset_token="reset_slack_token"
            ;;
        *)
            echo "$(date +'%r') : CRITICAL: Token type must be one of either IOTA or Slack!"
            return 1
            ;;
    esac
}

##############################################
# Prompts interactively to set Iru API URL
# Once API URL is validated, writes to config
# Globals:
#  iru_api_re
#  config_file
#  CONFIG_VALUE
# Outputs:
#  Writes input string to config.json
##############################################
function set_iru_api_url() {
    value_regex_pattern=${iru_api_re}
    prompt_for_value "Iru API URL" "INSTANCE.api(.eu).iru.com or INSTANCE.api(.eu).kandji.io"
    if grep -q "kandji\.io" <<< "${CONFIG_VALUE}"; then
        echo "WARNING: 'kandji.io' is still accepted but will be removed in a future major version; prefer 'INSTANCE.api(.eu).iru.com'"
    fi
    plutil -replace iota.api_url -string ${CONFIG_VALUE} -r "${config_file}"
}

##############################################
# Prompts interactively to set keystore
# for token storage; func recursively calls
# self until at least one keystore is defined
# Outputs:
#  Writes input bool to config.json
##############################################
function set_keystore() {
    echo
    if read -q "?Use ENV for token storage? (Y/N):"; then
        plutil -replace token_keystore.environment -bool true -r "${config_file}"
    else
        plutil -replace token_keystore.environment -bool false -r "${config_file}"
    fi
    echo
    if read -q "?Use keychain for token storage? (Y/N):"; then
        plutil -replace token_keystore.keychain -bool true -r "${config_file}"
    else
        plutil -replace token_keystore.keychain -bool false -r "${config_file}"
    fi
}

##############################################
# Prompts interactively to assign value
# to entry; func recursively calls self until
# value is defined or user interrupts w/SIGINT
# Arguments:
#  key_name; ${1}
#  example_val; ${2}
# Assigns:
#   CONFIG_VALUE
# Returns:
#   Recursively calls func if no val provided
##############################################
function prompt_for_value() {
    key_name=${1}
    example_val=${2}
    echo
    # @formatter:off
    read "CONFIG_VALUE?Enter value for ${key_name} (e.g. ${example_val}):
"
    # @formatter:on
    if [[ -n ${CONFIG_VALUE} ]]; then
        if grep -q -E "${value_regex_pattern}" <<< "${CONFIG_VALUE}"; then
            return 0
        else
            echo "\n$(date +'%r') : Provided value did not match expected sequence!"
            echo "$(date +'%r') : Accepted format is ${example_val}"
            echo "$(date +'%r') : Validate your input and try again; press CTRL+C to exit"
            prompt_for_value ${key_name} ${example_val}
        fi
    else
        echo "\n$(date +'%r') : No value provided!"
        echo "$(date +'%r') : Validate your input and try again; press CTRL+C to exit"
        prompt_for_value ${key_name} ${example_val}
    fi
}

##############################################
# Prompts interactively to assign secret value
# to entry; func recursively calls self until
# token is defined or user interrupts w/SIGINT
# Globals:
#   token_type
# Assigns:
#   BEARER_TOKEN
# Returns:
#   Recursively calls func if no val provided
##############################################
function prompt_for_secret() {
    echo
    read -s "BEARER_TOKEN?Enter ${token_type} token value: "
    if [[ -n ${BEARER_TOKEN} ]]; then
        if grep -q -w -E "${secret_regex_pattern}" <<< "${BEARER_TOKEN}"; then
            return 0
        else
            echo "\n$(date +'%r') : Provided token did not match expected sequence!"
            echo "$(date +'%r') : Validate your input and try again; press CTRL+C to exit"
            prompt_for_secret
        fi
    else
        echo "\n$(date +'%r') : No value provided for token!"
        echo "$(date +'%r') : Validate your input and try again; press CTRL+C to exit"
        prompt_for_secret
    fi
}

##############################################
# Retrieves token from ENV or keychain
# based on config settings; assigns token to
# global for API calls elsewhere
# Arguments:
#  token_name; ${1}
# Assigns:
#  BEARER_TOKEN
##############################################
function retrieve_token() {
    token_name=${1}
    unset BEARER_TOKEN
    if [[ ${env_store} == true ]]; then
        BEARER_TOKEN=${(P)token_name}
    fi
    if [[ -z ${BEARER_TOKEN} && ${keychain_store} == true ]]; then
        # Read the IOTA account first, falling back to the legacy KAPPA account so tokens
        # stored before the KAPPA IOTA rename keep working (remove fallback in a future major version)
        BEARER_TOKEN=$(security find-generic-password -w -a "IOTA" -s ${token_name} 2>/dev/null)
        if [[ -z ${BEARER_TOKEN} ]]; then
            BEARER_TOKEN=$(security find-generic-password -w -a "KAPPA" -s ${token_name} 2>/dev/null)
        fi
    fi
}

##############################################
# Checks config; if ENV is set to true,
# searches for token by name. If not found,
# prompts user to store secret in ENV
# Func calls itself to validate successful
# lookup of secret from ENV once stored
# Globals:
#   config_file
#   token_name
#   token_type
# Outputs:
#   Writes secret to ENV if not found
##############################################
function check_store_env() {
    # Validate expected secrets are stored if using ENV
    if [[ ${env_store} == true ]]; then
        # Check if env is undefined
        if [[ ! -v ${token_name} ]] || (( ${opts[(I)(-r|--reset)]} )); then
            echo
            if (( ${opts[(I)(-r|--reset)]} )) && check_set_reset_var; then
                return 0
            fi
            if read -q "?Store ${token_type} token in ENV? (Y/N):"; then
                prompt_for_secret "${token_type}"
                user_shell=$(dscl . -read /Users/${user} UserShell | cut -d ":" -f2)
                if grep -q -i zsh <<< ${user_shell}; then
                    dotfile_name=".zshenv"
                elif grep -q -i bash <<< ${user_shell}; then
                    dotfile_name=".bash_profile"
                else
                    dotfile_name=".profile"
                fi
                dotfile_path="/Users/${user}/${dotfile_name}"
                # Export token, write to dotfile
                if grep -q "export ${token_name}=" "${dotfile_path}"; then
                    # Update existing token value if present
                    sed -i '' "s|export ${token_name}=.*|export ${token_name}=${BEARER_TOKEN}|g" "${dotfile_path}"
                else
                    echo "export ${token_name}=${BEARER_TOKEN}" >> "${dotfile_path}"
                fi
                # shellcheck disable=SC1090
                source "${dotfile_path}"
                check_store_env
            fi
        else
            echo "\n$(date +'%r') : Valid ${token_type} token set in ENV"
        fi
    fi
}

##############################################
# Checks if reset flag is set; if true, checks
# if specified token is True; if so returns 0
# If not, sets token to true and returns 1
# Globals:
#  reset_token
# Assigns:
#  reset_token
##############################################
function check_set_reset_var() {
    if ${(P)reset_token}; then
        return 0
    fi
    # Have to eval here because reset_token could be IOTA or Slack
    eval ${reset_token}=true
    return 1
}

##############################################
# Prompts to remove the legacy "KAPPA" keychain
# item for the current token; deletes it on Y.
# Assumes the keychain is already unlocked.
# Args:
#   1: prompt text (the " (Y/N):" suffix is added)
# Globals:
#   token_name
##############################################
function remove_legacy_kappa_entry() {
    local prompt_text="${1}"
    echo
    if read -q "?${prompt_text} (Y/N):"; then
        if security delete-generic-password -a "KAPPA" -s ${token_name} >/dev/null 2>&1; then
            echo "\n\n$(date +'%r') : Removed legacy 'KAPPA' keychain item"
        else
            echo "\n\n$(date +'%r') : WARNING: Failed to remove legacy 'KAPPA' keychain item; it will be re-offered on the next run"
        fi
    else
        echo "\n\n$(date +'%r') : Left legacy 'KAPPA' keychain item in place"
    fi
}

##############################################
# Reconciles the legacy "KAPPA" keychain account
# with "IOTA". No KAPPA entry: no-op. KAPPA but no
# IOTA: copy KAPPA->IOTA, then prompt to remove
# KAPPA. Both present: offer to remove the now-
# redundant KAPPA. Re-offers removal each run until
# the legacy entry is gone (net-new IOTA tokens are
# handled downstream by check_store_keychain)
# Globals:
#   token_name
#   token_type
#   user_keychain_path
##############################################
function migrate_keychain_account() {
    local legacy_secret prompt_text

    # KAPPA not present, no-op return 0 (check_store_keychain handles a net-new IOTA token)
    if ! security find-generic-password -a "KAPPA" -s ${token_name} >/dev/null 2>&1; then
        return 0
    fi
    # Unlock once up front; the keychain stays unlocked for the add and/or delete below
    echo "$(date +'%r') : Enter your password if prompted to unlock keychain"
    if ! security unlock-keychain -u ${user_keychain_path}; then
        echo "$(date +'%r') : ERROR: Unable to unlock keychain; exiting"
        exit 1
    fi
    if security find-generic-password -a "IOTA" -s ${token_name} >/dev/null 2>&1; then
        # IOTA already exists and is authoritative; we do not reconcile if KAPPA holds a
        # different secret. Just offer to clear the redundant legacy entry.
        prompt_text="An 'IOTA' token already exists; remove the legacy 'KAPPA' keychain item for ${token_type} token?"
    else
        echo "$(date +'%r') : Found legacy KAPPA keychain item."
        # IOTA absent; copy the legacy secret forward, then offer to remove the legacy entry
        if ! legacy_secret=$(security find-generic-password -w -a "KAPPA" -s ${token_name} 2>/dev/null); then
            echo "$(date +'%r') : ERROR: Unable to read legacy 'KAPPA' secret; exiting"
            exit 1
        fi
        echo "$(date +'%r') : Migrating ${token_type} token from legacy keychain item to 'IOTA'"
        if ! security add-generic-password -U -a "IOTA" -s "${token_name}" -w "${legacy_secret}" -T "/usr/bin/security" -T "${ZSH_ARGZERO}" ${user_keychain_path}; then
            echo "$(date +'%r') : ERROR: Failed to add 'IOTA' keychain item for ${token_type} token."
            echo "$(date +'%r') : The legacy 'KAPPA' keychain item was left in place; no token was lost."
            echo "$(date +'%r') : Re-run this script to retry the migration."
            exit 1
        fi
        prompt_text="Remove legacy 'KAPPA' keychain item for ${token_type} token?"
    fi
    # Shared removal path for both states (keychain already unlocked at the top)
    remove_legacy_kappa_entry "${prompt_text}"
}

##############################################
# Checks config; if keychain is set to true,
# searches for token by name. If not found,
# prompts user to store secret in keychain
# (may prompt for PW to first unlock user KC)
# Func calls itself to validate successful
# lookup of secret from keychain once stored
# Globals:
#   token_type
# Outputs:
#   Writes secret to keychain if not found
##############################################
function check_store_keychain() {

    # Validate expected secrets are stored if using keychain
    if [[ ${keychain_store} == true ]]; then
        # Migrate legacy KAPPA entry to IOTA before storage checks.
        # Skip on --reset, which replaces the token outright.
        if (( ! ${opts[(I)(-r|--reset)]} )); then
            migrate_keychain_account
        fi
        # Check if keychain value for name is undefined; also proceed if reset flag is set
        if ! security find-generic-password -a "IOTA" -s ${token_name} >/dev/null 2>&1 || (( ${opts[(I)(-r|--reset)]} )); then
            echo
            if (( ${opts[(I)(-r|--reset)]} )) && check_set_reset_var; then
                return 0
            fi
            if read -q "?Store ${token_type} token in user keychain? (Y/N):"; then
                prompt_for_secret "${token_type}"
                echo "\n$(date +'%r') : Adding token to login keychain"
                echo "$(date +'%r') : Enter your password if prompted to unlock keychain"
                if ! security unlock-keychain -u ${user_keychain_path}; then
                    echo "$(date +'%r') : ERROR: Unable to unlock keychain; exiting"
                    exit 1
                fi
                security add-generic-password -U -a "IOTA" -s "${token_name}" -w "${BEARER_TOKEN}" \
                    -T "/usr/bin/security" -T "${ZSH_ARGZERO}" ${user_keychain_path}
                # Reset wrote a fresh IOTA token; offer to purge the now-stale legacy KAPPA
                # secret (keychain already unlocked above). Prompts rather than deleting
                # silently in case the item is referenced outside this tool. Migration is
                # skipped on --reset, so KAPPA state is unknown here and must be probed.
                if security find-generic-password -a "KAPPA" -s ${token_name} >/dev/null 2>&1; then
                    remove_legacy_kappa_entry "Found legacy 'KAPPA' keychain item for ${token_type} token. Would you like to remove it?"
                fi
                check_store_keychain
            fi
        else
            echo "\n$(date +'%r') : Valid ${token_type} token set in keychain"
        fi
    fi
}

##############################################
# Assigns token name from provided type
# Checks if ENV and/or keychain set for token
# storage; if true and token not set, prompts
# interactively to place token in store
# Globals:
#   token_type
##############################################
function prompt_store_secret() {
    if [[ ${config_only} == true ]]; then
        echo "\n$(date +'%r') : Running config-only; skipping secrets storage on host"
        return 0
    fi
    assign_token_name
    # Reset for each keystore method
    eval ${reset_token}=false
    check_store_env
    eval ${reset_token}=false
    check_store_keychain
}

##############################################
# Populates values for AutoPkg recipes,
# custom apps, and Self Service categories
# Calls Iru API to get custom apps and
# Self Service categories; uses AutoPkg to
# list recipes
# Outputs:
#  Writes to recipe_map_values.csv
#  Opens recipe_map_values.csv in default CSV viewer
# Globals:
#  iru_api
#  api_token
# Outputs:
#  Writes recipe_map_values.csv to disk
##############################################
function populate_values_for_map() {

    unset autopkg_recipes custom_apps ss_categories
    declare -a autopkg_recipes custom_apps ss_categories

    # Define API endpoints
    custom_apps_api="${iru_api}/api/v1/library/custom-apps"
    self_service_api="${iru_api}/api/v1/self-service/categories"
    retrieve_token "${iota_token_name}"
    if [[ -z ${BEARER_TOKEN} ]]; then
        echo "$(date +'%r') : WARNING: Valid IOTA token not found!"
        if read -q "?Provide IOTA token now for mapping? (Y/N):"; then
            token_type="IOTA"
            assign_token_name
            prompt_for_secret
        else
            echo "\n$(date +'%r') : CRITICAL: IOTA token not found in ENV or keychain!"
            echo "$(date +'%r') : CRITICAL: Please provide a valid token when prompted\nAlternatively, run ./setup.command to populate your config"
            exit 1
        fi
    fi
    echo "$(date +'%r') : Populating available AutoPkg recipes, Custom Apps, and Self Service categories..."
    echo "$(date +'%r') : Once recipe_map_values.csv is written, it will open in your default CSV viewer"
    echo "$(date +'%r') : Fill out recipe_map.json using values from created CSV"
    iota_token=${BEARER_TOKEN}

    if ! /usr/local/bin/autopkg version >/dev/null 2>&1 && [[ $(uname) == "Darwin" ]]; then
        echo "$(date +'%r') : WARNING: No AutoPkg install found!"
        echo "$(date +'%r') : WARNING: Skipping population of available recipes..."
        autopkg_recipes=()
    else
        # Create array of autopkg recipes
        # zsh splits entries by newline with (f)
        autopkg_recipes=("${(f)$(autopkg list-recipes)}") 2>/dev/null
    fi

    # Populate custom app and Self Service category arrays
    custom_apps_out=$(curl -s -L -X GET -H 'Content-Type application/json' -H "Authorization: Bearer ${iota_token}" "${custom_apps_api}")
    ss_categories_out=$(curl -s -L -X GET -H 'Content-Type application/json' -H "Authorization: Bearer ${iota_token}" "${self_service_api}")
    # Get counts of custom apps and Self Service categories for iteration
    custom_app_count=$(plutil -extract results raw -o - - <<< ${custom_apps_out})
    ss_category_count=$(plutil -convert raw -o - - <<< ${ss_categories_out})

    # Iterate through results, extract name, and append to array
    # shellcheck disable=SC2051
    for i in {0..$(( ${custom_app_count} - 1 ))}; do
        # shellcheck disable=SC2034
        custom_app_name=$(plutil -extract results.${i}.name raw -o - - <<< ${custom_apps_out})
        # Split on newline and append to array
        # shellcheck disable=SC2206
        custom_apps+=(${(f)custom_app_name})
    done

    # shellcheck disable=SC2051
    for i in {0..$(( ${ss_category_count} - 1 ))}; do
        # shellcheck disable=SC2034
        self_service_name=$(plutil -extract ${i}.name raw -o - - <<< ${ss_categories_out})
        # Split on newline and append to array
        # shellcheck disable=SC2206
        ss_categories+=("${(f)self_service_name}")
    done

    echo "\n$(date +'%r') : Found ${#autopkg_recipes} AutoPkg recipes, ${#custom_apps} custom apps, and ${#ss_categories} Self Service categories"

    echo "AutoPkg Recipes,Custom Apps,Self Service Categories" > "${abs_dir}/recipe_map_values.csv"
    # Get highest count of arrays to iterate through
    highest_count=$((${#autopkg_recipes} > ${#custom_apps} ? ${#autopkg_recipes} : ${#custom_apps}))
    # shellcheck disable=SC2051
    for i in {1..${highest_count}}; do
        echo "${autopkg_recipes[i]},${custom_apps[i]},${ss_categories[i]}" >> "${abs_dir}/recipe_map_values.csv"
    done

    if [[ ${use_recipe_map} != true ]]; then
        echo "$(date +'%r') : Recipe map currently inactive"
        if read -q "?Enable it now? (from recipe_map.json) (Y/N):"; then
            plutil -replace use_recipe_map -bool true -r "${config_file}"
            use_recipe_map=true
            echo "$(date +'%r') : Recipe map enabled"
        fi
    fi

    echo "\n$(date +'%r') : Populated recipe_map_values.csv with AutoPkg recipes, custom apps, and Self Service categories"
    echo "$(date +'%r') : Opening recipe_map_values.csv in default CSV viewer"
    open "${abs_dir}/recipe_map_values.csv"
}

##############################################
# Checks config; assigns name of IOTA token
# and optional Slack token; if IOTA token
# undefined in config, returns 1 for err
# Validates defined tokens are placed in
# designated keystore(s) and if not found,
# prompts interactively for user to populate
# Globals:
#   config_file
# Assigns:
#   token_type
#   iota_token_name
#   slack_token_name
##############################################
# shellcheck disable=SC2120
function main() {

    if [[ "${EUID}" -eq 0 ]]; then
        echo "$(date +'%r') : setup.command should NOT be run as superuser! Exiting..."
        exit 1
    fi

    format_stdout "Iru Orchestration Tool for AutoPkg (IOTA)"
    # Check opts array to ensure no arguments are passed in
    if [[ -z $(printf '%s\n' "${(@)opts}") ]]; then
        # No args is default program
        format_stdout "IOTA Initial Setup"
    fi

    # Seed config.json from the template on first run, then migrate any
    # legacy 'kandji' block to 'iota' before reading values
    bootstrap_config
    migrate_legacy_config_block
    # Read in config and assign values to vars
    read_config
    if (( ${opts[(I)(-m|--map)]} )); then
        format_stdout "IOTA Mapping Starting"
        populate_values_for_map
        format_stdout "IOTA Mapping Complete"
        exit 0
    fi

    if (( ${opts[(I)(-r|--reset)]} )); then
        format_stdout "IOTA Reset Starting"
        reset_iru_url=false
        reset_keystore=false
        reset_iota_token=false
        reset_slack_token=false
        reset_values
        format_stdout "IOTA Reset Complete"
        exit 0
    fi

    # If flag is set for config-only, don't offer to store secrets
    if (( ${opts[(I)(-c|--config)]} )); then
        format_stdout "IOTA Config Only"
        config_only=true
    else
        config_only=false
    fi

    # Run prechecks to validate config file and on-disk
    prechecks

    format_stdout "IOTA Setup Complete"
}

###############
##### MAIN ####
###############

main
