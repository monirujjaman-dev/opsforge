#!/usr/bin/env bats
setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  source "$ROOT/core/common.sh"
}
@test "safe names accept simple identifiers" {
  run opsforge_safe_name "app-01.prod"
  [ "$status" -eq 0 ]
}
@test "safe names reject shell metacharacters" {
  run opsforge_safe_name 'bad;rm -rf /'
  [ "$status" -ne 0 ]
}
@test "generated identifiers are non-empty" {
  run opsforge_id
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}
