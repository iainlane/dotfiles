def revision:
  . as $ref
  | $refs[0][$ref] // error("Unknown revision for " + $name + ": " + $ref);

def repository:
  .url = $url | .revision |= revision;

map(if .name == $name then
  .repository |= repository
  | .comparisonRevision |= revision
  | .calibration[].repository |= repository
  | .repository.revision as $base
  | .verification[].command |= map(if . == "@baseRevision@" then $base else . end)
else . end)
