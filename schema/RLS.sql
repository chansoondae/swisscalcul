alter table itineraries enable row level security;
alter table itinerary_days enable row level security;
alter table recommendations enable row level security;

create policy "owner can read/write"
on itineraries for all
using (auth.uid() = user_id)
with check (auth.uid() = user_id);

create policy "by parent itin"
on itinerary_days for all
using (exists (select 1 from itineraries i where i.id=itin_id and i.user_id=auth.uid()))
with check (exists (select 1 from itineraries i where i.id=itin_id and i.user_id=auth.uid()));

create policy "recs by parent itin"
on recommendations for all
using (exists (select 1 from itineraries i where i.id=itin_id and i.user_id=auth.uid()))
with check (exists (select 1 from itineraries i where i.id=itin_id and i.user_id=auth.uid()));
