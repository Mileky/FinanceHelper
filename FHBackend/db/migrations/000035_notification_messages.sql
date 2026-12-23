-- +goose Up
UPDATE in_app_notifications n
SET message = 'Срок платежа' || CASE WHEN o.kind='DEBT' THEN ' по долгу' ELSE '' END ||
              ' «' || o.name || '»' ||
              substr(n.message, char_length('Срок платежа') + 1)
FROM scheduled_occurrences o
WHERE n.owner_id=o.owner_id AND n.entity_type='OCCURRENCE' AND n.entity_id=o.id
  AND n.closed_at IS NULL AND n.category='PAYMENTS' AND o.kind IN ('DEBT','RECURRING')
  AND (n.message LIKE 'Срок платежа — %' OR n.message LIKE 'Срок платежа сегодня, %'
       OR n.message LIKE 'Срок платежа истёк %');

UPDATE in_app_notifications n
SET message = 'Лимит категории «' || l.label || '»' ||
              substr(n.message, char_length('Лимит категории') + 1)
FROM budget_thresholds t
JOIN category_budget_limits l ON l.owner_id=t.owner_id AND l.budget_id=t.budget_id AND l.revision=t.revision-1
WHERE n.owner_id=t.owner_id AND n.entity_type='BUDGET' AND n.entity_id=t.budget_id
  AND n.closed_at IS NULL AND n.category='BUDGET' AND n.message LIKE 'Лимит категории за %'
  AND n.detail=coalesce('user:'||l.user_category_id::text,'system:'||l.system_code);

-- +goose Down
SELECT 1;
