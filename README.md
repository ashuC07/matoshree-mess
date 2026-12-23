# Matoshree Mess

| Part | Page | Who uses it |
|---|---|---|
| Home page (animated) | `site/index.html` | Everyone |
| Admin website | `site/admin.html` | Admin |
| Student QR card | `site/card.html#token` | Student (link sent by admin) |
| Scanner app | `site/scanner/` | Admin only |

## Setup (free)

1. **Database:** make a project at supabase.com. Open SQL Editor, paste all of `database/schema.sql`, run it.
2. **Admin account:** Authentication > Users > Add user (email + password, tick auto confirm). Then run in SQL Editor:
   ```sql
   insert into public.admins (user_id) select id from auth.users where email = 'you@example.com';
   ```
3. **Keys:** in `site/config.js` paste your Project URL and publishable (anon) key. Never paste the secret / service_role key.
4. **Put it online:** drag the `site` folder onto app.netlify.com/drop (or use Vercel / GitHub Pages). The camera needs https.
5. **Scanner on phone:** open `https://your-site/scanner/` in Chrome > menu > Add to Home screen.

## Daily use
- Add member, choose 1 or 2 meals, dates fill to one month. Send the QR link on WhatsApp.
- At the counter, scan. Green = give food, red = reason is shown.
- After payment, press **Renew 1 month**. The student keeps the same QR.

## Rules
- 2-meal plan: once during lunch time and once during dinner time each day.
- 1-meal plan: once a day (lunch only, dinner only, or either).
- Outside meal timings nothing is accepted. Times are India time.
- A missed meal does not carry over.

## Know this
A student can screenshot the QR and give it to a friend. It still works only once per meal,
but check that the name on the scanner matches the person. If a QR leaks, press **New QR**.

## Home page
Edit menu, prices and fallback timings in `site/content.js`. The menu in it is a sample.
Once Supabase is connected, the timings set by the admin show on the home page.
