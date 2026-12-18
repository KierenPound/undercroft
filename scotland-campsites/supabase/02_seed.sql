-- Starter campsites, so the map is not empty on first load.
--
-- Coordinates are approximate to within a few hundred metres — they are here
-- to be corrected, or simply deleted from the app once you have added your own.
-- Add the real Google Maps link for each as you go, so the panel's "Campsite
-- page" button appears.
--
-- The insert is guarded, so re-running this file on a populated table does
-- nothing rather than stacking up duplicates.

insert into public.campsites (name, lat, lng, notes, added_by)
select v.name, v.lat, v.lng, v.notes, v.added_by
from (
  values
    ('Sligachan, Isle of Skye', 57.2910, -6.1730,
     'At the foot of the Cuillin, with the bridge over the river. A good base if you want the ridge. Midgey in still weather — take the head nets.', 'seed'),
    ('Glencoe', 56.6730, -5.1020,
     'In the glen itself rather than the village, so you are among the mountains. Get in early in summer; it fills.', 'seed'),
    ('Applecross', 57.4330, -5.8140,
     'Reached over the Bealach na Bà, which is not a road to take a big van over in a hurry — or in poor visibility at all. The west-coast run round by Shieldaig is the sensible alternative.', 'seed'),
    ('Ullapool', 57.8950, -5.1600,
     'Useful staging point before the ferry to Stornoway. Fuel, shops and a chippy within walking distance.', 'seed')
) as v(name, lat, lng, notes, added_by)
where not exists (select 1 from public.campsites);
