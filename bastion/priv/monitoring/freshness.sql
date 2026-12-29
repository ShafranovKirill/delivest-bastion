-- Run from a separate observer. Only the aggregate timestamp may leave the DB.
SELECT max(c.minute) AT TIME ZONE 'UTC' AS last_complete
FROM check_cycles c
WHERE c.state = 'planned'
  AND c.minute BETWEEN (now() AT TIME ZONE 'UTC') - interval '3 minutes'
                   AND (now() AT TIME ZONE 'UTC')
  AND c.expected = (
    SELECT count(*) FROM minute_checks m
    WHERE m.minute = c.minute AND m.state IN ('complete', 'superseded')
  );
