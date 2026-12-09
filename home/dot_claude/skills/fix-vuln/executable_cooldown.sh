#!/usr/bin/env bash
#
# The 7-day rule for fix-vuln: pick a patched release that has been public
# long enough to trust.
#
# Usage: cooldown.sh <ecosystem> <package> <current-version> <vulnerable-range>...
#
#   ecosystem  npm, rubygems or pypi (case-insensitive)
#   range      advisory ranges in GitHub's vulnerable_version_range form:
#              comma-separated <, <=, >, >= or = constraints that must all
#              hold, e.g. '>= 8.0.0, < 8.23.1'. One range per line; an
#              argument may hold several lines (a "$(gh api ...)" capture),
#              but must hold at least one range. Pass every range of every
#              advisory on the ticket for this package.
#
# A release is patched when it falls in none of the ranges. Prereleases, and
# deprecated, yanked or unpublished releases, never count. Prints one result:
#
#   clean <version>                            exit 0: the current version is
#                                              in none of the ranges; this copy
#                                              needs nothing
#
# Otherwise, of the patched releases above the current version:
#
#   pick <version> <published>                 exit 0: the lowest one in the
#                                              current major that is at least
#                                              COOLDOWN_DAYS old
#   young <version> <published> <eligible>     exit 4: the current major has
#                                              some, all too young; this is the
#                                              one that becomes eligible first
#   other <version> <published>                with exit 4 or 5: the lowest
#                                              eligible one in a higher major
#   none                                       exit 3: no patched release
#
# Exit 5 means the current major has no patched release at all (the plan
# path). Dates are UTC YYYY-MM-DD. For 0.x versions the major is the 0.y pair.
#
#        cooldown.sh --age <ecosystem> <package> <version>
#
# Checks one exact release, stable or not, for fix-vuln's lockfile check:
#
#   ok <version> <published>                   exit 0: at least COOLDOWN_DAYS old
#   young <version> <published> <eligible>     exit 4: too young
#   missing <version>                          exit 3: the registry doesn't list
#                                              it, or the package (HTTP 404: a
#                                              private package)
#
# Both modes exit 1 when a registry fetch fails or answers with something
# unreadable or with no releases at all, and 2 on bad arguments.
#
# Versions are ordered with sort -V, ranked once, so a package with thousands
# of releases still answers in one jq pass.
#
# Env: COOLDOWN_DAYS (7), NOW epoch seconds (now), CURL_BIN the curl to call
# (tests point it at a fake).

set -euo pipefail

curl_bin=${CURL_BIN:-curl}
days=${COOLDOWN_DAYS:-7}
now=${NOW:-$(date +%s)}

usage() {
  [ -z "${1:-}" ] || echo "cooldown: $1" >&2
  echo 'usage: cooldown.sh <ecosystem> <package> <current-version> <vulnerable-range>...' >&2
  echo '       cooldown.sh --age <ecosystem> <package> <version>' >&2
  exit 2
}

fail() {
  echo "cooldown: $1" >&2
  exit 1
}

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

version_re='^[0-9][0-9A-Za-z.+-]*$'
constraint_re='^(<=|>=|<|>|=)[[:space:]]*[vV]?([0-9][0-9A-Za-z.+-]*)$'
package_re='^[A-Za-z0-9@][A-Za-z0-9@/._-]*$'

# version <raw> -- trimmed, leading v dropped; usage error if it isn't one.
version() {
  local v
  v=$(trim "$1")
  v=${v#[vV]}
  [[ $v =~ $version_re ]] || usage "not a version: $1"
  printf '%s' "$v"
}

[[ $days =~ ^[0-9]+$ ]] || usage "COOLDOWN_DAYS must be a whole number of days"
[[ $now =~ ^[0-9]+$ ]] || usage "NOW must be epoch seconds"

mode=pick
if [ "${1:-}" = --age ]; then
  mode=age
  shift
  [ "$#" -eq 3 ] || usage
else
  [ "$#" -ge 4 ] || usage
fi
ecosystem=$(trim "$1" | tr '[:upper:]' '[:lower:]')
package=$(trim "$2")
current=$(version "$3")
shift 3
case $ecosystem in
  npm | rubygems | pypi) ;;
  *) usage "unsupported ecosystem: $ecosystem" ;;
esac
[[ $package =~ $package_re ]] || usage "not a package name: $package"

# Each range becomes a JSON array of [op, version] pairs. Both are limited to
# the characters the regexes allow, so building the JSON by hand is safe.
ranges=
bounds=()
for arg in "$@"; do
  found=
  while IFS= read -r range; do
    [ -n "$(trim "$range")" ] || continue
    found=1
    pairs=
    rest=$range
    while :; do
      c=$(trim "${rest%%,*}")
      [[ $c =~ $constraint_re ]] || usage "not a version range: $range"
      pairs+="${pairs:+,}[\"${BASH_REMATCH[1]}\",\"${BASH_REMATCH[2]}\"]"
      bounds+=("${BASH_REMATCH[2]}")
      [[ $rest == *,* ]] || break
      rest=${rest#*,}
    done
    ranges+="${ranges:+,}[$pairs]"
  done <<<"$arg"
  [ -n "$found" ] || usage "an argument holds no version range"
done
ranges="[$ranges]"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

case $ecosystem in
  npm)
    url="https://registry.npmjs.org/${package//\//%2f}"
    # Releases are the keys of .versions that have a publish time; the rest of
    # .time is unpublished versions plus created/modified stamps.
    adapter='.time as $t | .versions | to_entries[] | select($t[.key] != null)
      | [.key, ($t[.key] | epoch),
         (if (.key | test("-")) or ((.value.deprecated // "") != "") then 0 else 1 end)]'
    ;;
  rubygems)
    url="https://rubygems.org/api/v1/versions/${package}.json"
    # One entry per platform: a release dates from its first build.
    adapter='group_by(.number)[]
      | [.[0].number, (map(.created_at | epoch) | min),
         (if any(.[]; .prerelease == true or .yanked == true) then 0 else 1 end)]'
    ;;
  pypi)
    # PEP 503: lowercase, and runs of -, _ and . become one -.
    name=$(printf '%s' "$package" | tr '[:upper:]' '[:lower:]' | sed -E 's/[-_.]+/-/g')
    url="https://pypi.org/pypi/${name}/json"
    # A release with no files can't be installed. Stable means a final or
    # post release with at least one file that isn't yanked.
    adapter='.releases | to_entries[] | select(.value | length > 0)
      | [.key, (.value | map(.upload_time_iso_8601 | epoch) | min),
         (if (.key | test("^[0-9]+(\\.[0-9]+)*(\\.post[0-9]+)?$")) and any(.value[]; .yanked != true)
          then 1 else 0 end)]'
    ;;
esac

status=$("$curl_bin" -fsSL --max-time 30 -o "$work/body" -w '%{http_code}' "$url" 2>"$work/curl-err") || {
  if [ "$mode" = age ] && [ "$status" = 404 ]; then
    echo "missing $current"
    exit 3
  fi
  fail "fetch failed: $url: $(head -n 1 "$work/curl-err")"
}

# releases: version<TAB>epoch<TAB>stable(1|0)
jq -r 'def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601; '"$adapter"' | @tsv' \
  "$work/body" >"$work/releases" 2>/dev/null ||
  fail "unreadable response from $url"
# jq reads an empty body as no input at all: a proxy answering 200 with
# nothing must not look like a package with no fix.
[ -s "$work/releases" ] || fail "no releases in the response from $url"

# finish -- print $work/result's lines but the last, then exit with the last.
finish() {
  sed '$d' "$work/result"
  exit "$(tail -n 1 "$work/result")"
}

if [ "$mode" = age ]; then
  jq -n -r --rawfile releases "$work/releases" --arg v "$current" \
    --argjson now "$now" --argjson days "$days" '
    def day: strftime("%Y-%m-%d");
    [$releases | split("\n")[] | select(length > 0) | split("\t") | select(.[0] == $v) | .[1] | tonumber] as $t
    | if ($t | length) == 0 then ["missing \($v)", 3]
      elif $now - $t[0] >= $days * 86400 then ["ok \($v) \($t[0] | day)", 0]
      else ["young \($v) \($t[0] | day) \($t[0] + $days * 86400 | day)", 4]
      end
    | .[]' >"$work/result" 2>"$work/jq-err" ||
    fail "could not read release dates: $(head -n 1 "$work/jq-err")"
  finish
fi

# One sort -V over every version in play gives each a rank; jq then compares
# ranks. uniq, not sort -u: two different strings that sort as equal must both
# keep a rank.
{
  cut -f1 "$work/releases"
  printf '%s\n' "$current" "${bounds[@]}"
} | sort -V | uniq >"$work/order"
jq -R -s 'split("\n") | map(select(length > 0)) | to_entries | map({key: .value, value: .key}) | from_entries' \
  "$work/order" >"$work/ranks"

jq -n -r --rawfile releases "$work/releases" --slurpfile ranks "$work/ranks" \
  --argjson ranges "$ranges" --arg current "$current" \
  --argjson now "$now" --argjson days "$days" '
  ($ranks[0]) as $rank
  | def r: $rank[.];
    def major: split(".") as $p | if $p[0] == "0" then "0.\($p[1] // "")" else $p[0] end;
    def day: strftime("%Y-%m-%d");
    def holds($c): r as $x | ($c[1] | r) as $b
      | if $c[0] == "<" then $x < $b elif $c[0] == "<=" then $x <= $b
        elif $c[0] == ">" then $x > $b elif $c[0] == ">=" then $x >= $b
        else $x == $b end;
    def vulnerable: . as $v | any($ranges[]; all(.[]; . as $c | $v | holds($c)));
  ($days * 86400) as $win
  | ($current | major) as $maj
  | ($current | r) as $cr
  | [$releases | split("\n")[] | select(length > 0) | split("\t")
     | {v: .[0], t: (.[1] | tonumber), stable: (.[2] == "1")}
     | select(.stable and (.v | r) > $cr and (.v | vulnerable | not))
     | . + {rank: (.v | r), maj: (.v | major), old: ($now - .t >= $win)}] as $cand
  | ($cand | map(select(.maj == $maj))) as $same
  | ($same | map(select(.old)) | sort_by(.rank) | first) as $pick
  | ($cand | map(select(.maj != $maj and .old)) | sort_by(.rank) | first) as $other
  | (if $other then ["other \($other.v) \($other.t | day)"] else [] end) as $other_line
  | if ($current | vulnerable | not) then ["clean \($current)", 0]
    elif ($cand | length) == 0 then ["none", 3]
    elif $pick then ["pick \($pick.v) \($pick.t | day)", 0]
    elif ($same | length) > 0 then
      ($same | sort_by(.t, .rank) | first) as $y
      | ["young \($y.v) \($y.t | day) \($y.t + $win | day)"] + $other_line + [4]
    else $other_line + [5]
    end
  | .[]' >"$work/result" 2>"$work/jq-err" ||
  fail "could not compare versions: $(head -n 1 "$work/jq-err")"
finish
