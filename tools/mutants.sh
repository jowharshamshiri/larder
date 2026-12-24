#!/bin/bash
# Copyright 2026 The larder contributors
# SPDX-License-Identifier: Apache-2.0

# Shows that larder's tests find defects: breaks one thing in each of many copies of the can, and checks that the test
# named for it fails. The copies are packages of one build, which runs JOBS actions at a time (default 4).
#
#   tools/mutants.sh WORK [NAME...]
#
# WORK, which must not exist, gets the copies and the logs. NAMEs run only those mutants. The tests run with proofs off,
# since few contracts speak of a result and the proofs would accept most of these defects.

set -euo pipefail
root=$(dirname "$(dirname "$(realpath "$0")")")
[ $# -ge 1 ] || { echo "usage: $0 WORK [NAME...]" >&2; exit 2; }
[ ! -e "$1" ] || { echo "error: $1 exists" >&2; exit 1; }
mkdir -p "$1"
work=$(realpath "$1")
shift
only=" $* "
names=()
tests=()

# copy NAME: a package with the can's code, whose proofs are off.
copy() {
  mkdir "$work/$1"
  cp -r "$root/src" "$root/specs" "$root/proofs" "$work/$1/"
  sed -E 's/^(rattle_library|rattle_test)\($/&\n    proved = False,/' "$root/BUILD.bazel" > "$work/$1/BUILD.bazel"
}

# mutant NAME TEST FILE OLD NEW: OLD must be in FILE exactly once.
mutant() {
  local name=$1 test=$2 file=$3 old=$4 new=$5 source rest
  source=$(cat "$root/src/$file"; echo .)
  source=${source%.}
  rest=${source#*"$old"}
  [ "$rest" != "$source" ] || { echo "error: $name: $file has no such text" >&2; exit 1; }
  [ "${rest#*"$old"}" = "$rest" ] || { echo "error: $name: $file has that text more than once" >&2; exit 1; }
  grep -F "fn $test()" "$root/src/tests.rt" > /dev/null || { echo "error: $name: there is no test $test" >&2; exit 1; }
  [ "$only" = "  " ] || [[ $only == *" $name "* ]] || return 0
  names+=("$name")
  tests+=("$test")
  copy "$name"
  printf '%s' "${source/"$old"/"$new"}" > "$work/$name/src/$file"
}

cp "$root/MODULE.bazel" "$work/"
copy unbroken

# Storing.
mutant store-partial section_3_only_a_final_whole_response_to_get_is_stored policy.rt 'status == 206 || status == 304 {' 'status == 304 {'
mutant store-head section_3_only_a_final_whole_response_to_get_is_stored policy.rt 'if request.method() != b"GET" || status < 200' 'if request.method() == b"POST" || status < 200'
mutant store-informational section_3_only_a_final_whole_response_to_get_is_stored policy.rt 'status < 200 ||' 'status < 100 ||'
mutant store-status section_3_a_response_needs_a_reason_to_be_stored policy.rt 'status == 410 ||' 'status == 403 ||'
mutant store-public section_3_a_response_needs_a_reason_to_be_stored policy.rt '|| has(&said, b"public")' ''
mutant store-shared section_3_a_response_needs_a_reason_to_be_stored policy.rt 'has(&said, b"max-age") ||' 'has(&said, b"max-age") || has(&said, b"s-maxage") ||'
mutant hop-named section_3_1_fields_for_one_connection_are_not_stored policy.rt '&& !is_among(&connection, field.0)' ''
mutant hop-known section_3_1_fields_for_one_connection_are_not_stored policy.rt 'same(name, b"Upgrade") ||' ''
mutant update-length section_3_2_a_304_replaces_fields_but_not_the_length policy.rt 'if !is_length(&field.0) {' 'if true {'
mutant update-case section_3_2_a_304_replaces_fields_but_not_the_length fields.rt 'if lower(a[i]) != lower(b[i])' 'if a[i] != b[i]'
mutant update-age section_3_2_a_304_replaces_fields_but_not_the_length policy.rt 'same(&field.0, b"Age") ||' ''
mutant update-date section_4_2_3_after_a_304_without_a_date_the_age_counts_from_its_receipt policy.rt '|| same(&field.0, b"Date")' ''
mutant other-request section_4_3_4_a_304_to_another_request_changes_nothing policy.rt '!self.selects(request) || !self.is_validated_by' '!self.is_validated_by'

# Serving.
mutant latest section_4_of_several_responses_the_latest_is_served store.rt 'found.is_none() || entry.policy.date() > latest' 'found.is_none()'
mutant age-twice section_4_a_response_is_served_with_its_present_age store.rt 'keeps_age || !same(&field.0, b"Age")' 'true'
mutant age-old-room section_5_1_a_validated_response_has_no_old_age store.rt '_ => (entry, Age::Absent),' '_ => (entry, Age::OfThe304),'
mutant age-old-no-store section_5_1_a_validated_response_has_no_old_age store.rt 'None => (entry, Age::Absent),' 'None => (entry, Age::OfThe304),'
mutant age-of-304 section_5_1_a_validated_response_has_no_old_age store.rt '(Entry { key, policy, reason, body, cost }, Age::OfThe304)' '(Entry { key, policy, reason, body, cost }, Age::Absent)'
mutant age-first section_5_1_the_first_age_counts policy.rt 'list(&text).first()' 'list(&text).last()'
mutant age-digits section_4_a_response_is_served_with_its_present_age fields.rt 'digits[digits.len() - 1 - k]' 'digits[k]'
mutant other-key section_4_a_response_is_served_with_its_present_age store.rt 'let is_wanted = entry.key.as_slice() == key &&' 'let is_wanted ='
mutant vary-absent section_4_1_vary_chooses_by_the_fields_of_the_request policy.rt '(None, None) => true,
        _ => false,' '_ => true,'
mutant vary-star section_4_1_vary_chooses_by_the_fields_of_the_request policy.rt 'if name.as_slice() == b"*" {' 'if false {'
mutant vary-replaces section_4_1_what_varies_is_kept_side_by_side store.rt 'Some(request) => entry.policy.selects(request),' 'Some(_) => true,'

# Freshness and age.
mutant max-age-first section_4_2_1_max_age_goes_before_expires fields.rt 'return match &directive.1 {
                Some(text) => Some(delta_seconds(text)),
                None => Some(None),' 'return match &directive.1 {
                Some(_) => None,
                None => Some(None),'
mutant expires-date section_4_2_1_max_age_goes_before_expires policy.rt 'dated(&fields, b"Date").unwrap_or(received)' 'received.saturating_sub(1)'
mutant max-age-wrong section_4_2_1_what_cannot_be_read_is_stale policy.rt 'if let Some(most) = seconds(said, b"max-age") {
        return most.unwrap_or(0);' 'if let Some(Some(most)) = seconds(said, b"max-age") {
        return most;'
mutant expires-wrong section_4_2_1_what_cannot_be_read_is_stale policy.rt 'if value(fields, b"Expires").is_some() {' 'if dated(fields, b"Expires").is_some() {'
mutant tenth section_4_2_2_a_tenth_of_the_time_since_the_last_change policy.rt '/ 10,' '/ 5,'
mutant heuristic-any section_4_2_2_a_tenth_of_the_time_since_the_last_change policy.rt 'if !is_heuristic(status) && !has(said, b"public") {' 'if false {'
mutant age-apparent section_4_2_3_the_age_is_the_larger_of_two policy.rt 'if apparent > corrected { apparent } else { corrected }' 'corrected'
mutant age-delay section_4_2_3_the_age_is_the_larger_of_two policy.rt 'said.saturating_add(self.received.saturating_sub(self.sent))' 'said'
mutant age-resident section_4_2_3_the_age_is_the_larger_of_two policy.rt 'initial.saturating_add(now.saturating_sub(self.received))' 'initial'
mutant revalidate section_4_2_4_some_responses_are_never_served_stale policy.rt 'if self.must_revalidate && age >= self.lifetime {' 'if false {'
mutant fresh-at-end section_4_2_4_some_responses_are_never_served_stale policy.rt 'self.lifetime > age.saturating_add(margin)' 'self.lifetime >= age.saturating_add(margin)'

# Validation and invalidation.
mutant condition-tag section_4_3_1_validators_make_conditions policy.rt 'copy(b"If-None-Match")' 'copy(b"If-Match")'
mutant condition-date section_4_3_1_validators_make_conditions policy.rt 'copy(b"If-Modified-Since")' 'copy(b"If-Unmodified-Since")'
mutant other-tag section_4_3_4_a_304_is_for_the_response_with_its_etag policy.rt 'new.as_slice() == held.as_slice() || new' 'true || new'
mutant weak-tag section_4_3_4_a_304_is_for_the_response_with_its_etag policy.rt '&& opaque(new) == opaque(held)' ''
mutant other-status section_4_3_4_a_304_is_for_the_response_with_its_etag policy.rt 'if response.status() != 304 {' 'if false {'
mutant freshen-times section_4_3_4_a_304_makes_the_stored_response_fresh policy.rt 'Some(Policy::of(self.status, fields, vary, sent, received))' 'Some(Policy::of(self.status, fields, vary, self.sent, self.received))'
mutant unsafe-error section_4_4_an_unsafe_request_drops_what_is_stored store.rt 'response.status() < 400' 'response.status() < 600'
mutant unsafe-kept section_4_4_an_unsafe_request_drops_what_is_stored store.rt 'if response.status() >= 200 &&' 'if response.status() >= 400 &&'
mutant safe-options section_4_4_an_unsafe_request_drops_what_is_stored fields.rt '|| self.method == b"OPTIONS"' ''

# Directives.
mutant quoted-comma section_5_2_a_quoted_comma_separates_nothing fields.rt "if b == b',' && !is_quoted {" "if b == b',' {"
mutant quote-open section_5_2_a_quote_that_is_never_closed_hides_nothing fields.rt "if current[i] == b',' && i > opened {" 'if false {'
mutant quote-start section_5_2_a_quote_that_is_never_closed_hides_nothing fields.rt "if current[i] == b',' && i > opened {" "if current[i] == b',' {"
mutant quoted-escape section_5_2_a_quoted_comma_separates_nothing fields.rt "is_quoted && b == b'\\\\'" 'false'
mutant directive-case section_5_2_a_quoted_comma_separates_nothing fields.rt 'name.push(lower(b));' 'name.push(b);'
mutant asked-age section_5_2_1_a_request_says_how_fresh policy.rt 'age > most.unwrap_or(0)' 'age >= most.unwrap_or(0)'
mutant asked-stale section_5_2_1_a_request_says_how_fresh policy.rt 'age.saturating_sub(self.lifetime) <= most' 'age.saturating_sub(self.lifetime) < most'
mutant asked-stale-wrong section_5_2_1_a_request_says_how_fresh policy.rt '_ => is_bare(asked, b"max-stale"),' '_ => true,'
mutant asked-margin section_5_2_1_a_request_says_how_fresh policy.rt 'Some(least) => least.unwrap_or(self.lifetime),' 'Some(_) => 0,'
mutant asked-no-cache section_5_2_1_a_request_says_how_fresh policy.rt 'if self.no_cache || has(&asked, b"no-cache") {' 'if self.no_cache {'
mutant asked-no-store section_5_2_1_5_a_request_with_no_store_leaves_no_trace policy.rt '|| has(&lent_directives(request.fields()), b"no-store")' ''
mutant lookup-no-store section_5_2_1_5_a_request_with_no_store_leaves_no_trace store.rt '        if has(&lent_directives(request.fields()), b"no-store") {' '        if false {'
mutant said-no-store section_5_2_2_a_response_says_what_may_be_done policy.rt 'if has(&said, b"no-store") ||' 'if'
mutant said-no-cache section_5_2_2_a_response_says_what_may_be_done policy.rt 'let no_cache = has(&said, b"no-cache");' 'let no_cache = false;'
mutant understood section_5_2_2_a_response_says_what_may_be_done policy.rt '&& !is_understood(status)' '&& false'

# The store.
mutant 304-no-store a_304_with_no_store_changes_nothing policy.rt '|| has(&lent_directives(response.fields()), b"no-store")' ''
mutant count-vary a_store_counts_all_that_it_keeps store.rt 'for name in policy.vary() {
        total = total.checked_add(FIELD_COST)?' 'for name in policy.vary() {
        total = total.checked_add(0)?'
mutant use-order a_full_store_drops_the_least_recently_used store.rt 'let entry = self.entries.remove(index);
        self.entries.insert(0, entry);' 'let entry = self.entries.remove(index);
        self.entries.push(entry);'
mutant too-large a_full_store_drops_the_least_recently_used store.rt 'if cost > self.limit {
            return false;' 'if cost > self.limit {
            self.clear();
            return false;'
mutant 304-among-several section_4_3_4_a_304_finds_its_response_among_several store.rt 'Some(response) => entry.policy.is_validated_by(response),' 'Some(_) => true,'
mutant 304-without-validator section_4_3_4_a_304_finds_its_response_among_several store.rt 'if !has_validator(response) && self.are_several(key, request) {' 'if false {'
mutant 304-one-of-one section_4_3_4_a_304_finds_its_response_among_several store.rt 'if !has_validator(response) && self.are_several(key, request) {' 'if !has_validator(response) {'
mutant 304-incomparable section_4_3_4_a_304_is_for_the_response_with_its_etag policy.rt '_ => !has_validator(response),' '_ => tag.is_none(),'
mutant 304-others section_4_3_4_a_304_finds_its_response_among_several store.rt 'let entry = self.take(index);
        self.drop_matching(key, Some(request));' 'let entry = self.take(index);'
mutant 304-vary section_4_1_a_304_can_change_what_varies policy.rt 'varying(request, value(&fields, b"Vary"))?' 'self.vary.clone()'
mutant older-kept a_newer_response_replaces_the_older_even_if_it_is_not_stored store.rt 'policy.is_some() || status < 500' 'policy.is_some()'
mutant older-dropped a_newer_response_replaces_the_older_even_if_it_is_not_stored store.rt 'policy.is_some() || status < 500' 'true'
mutant 304-too-large a_304_keeps_to_the_limit store.rt 'Some(cost) if cost <= limit =>' 'Some(cost) if cost <= limit && false =>'
mutant most-fields a_response_has_limits policy.rt 'if response.fields().len() > MAX_FIELDS || has(&lent_directives(request' 'if response.fields().len() >= MAX_FIELDS || has(&lent_directives(request'
mutant most-updated a_response_has_limits policy.rt 'if fields.len() > MAX_FIELDS {' 'if false {'
mutant most-names a_response_has_limits policy.rt 'if wanted.len() > MAX_NAMES {' 'if false {'

[ ${#names[@]} -gt 0 ] || { echo "error: no mutant has such a name" >&2; exit 1; }
status=0
(cd "$work" && "$root/tools/bazel.sh" test --keep_going --jobs="${JOBS:-4}" --test_output=errors //...) > "$work/build.log" 2>&1 || status=$?
(cd "$work" && "$root/tools/bazel.sh" shutdown)
log_of() { echo "$work/bazel-testlogs/$1/larder_test/test.log"; }

# Without a defect every test has to pass, or a failure would say nothing. Bazel's status is 3 when only tests fail.
[ "$status" = 3 ] || { echo "error: the build ended with $status and not with failed tests: see $work/build.log" >&2; exit 1; }
grep -E '^//unbroken:larder_test .*PASSED' "$work/build.log" > /dev/null ||
  { echo "error: the tests do not pass on the code as it is: see $work/build.log" >&2; exit 1; }

missed=0
for i in "${!names[@]}"; do
  name=${names[i]}
  test=${tests[i]}
  if grep -E "$test.*(FAILED|failed)|(FAILED|failed).*$test" "$(log_of "$name")" > /dev/null; then
    echo "found   $name: the test $test fails"
  else
    echo "MISSED  $name: the test $test does not fail: see $(log_of "$name")"
    missed=1
  fi
done
[ $missed = 0 ] || exit 1
echo "every defect was found: ${#names[@]}"
