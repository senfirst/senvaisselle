import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
const cors = { 'Access-Control-Allow-Origin': Deno.env.get('PUBLIC_URL') ?? '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type' };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    const asUser = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } } });
    const { data: { user } } = await asUser.auth.getUser();
    if (!user) return json({ error: 'Non connecté' }, 401);
    const db = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const { kind, ref, method } = await req.json();
    if (method !== 'wave') throw new Error('Moyen de paiement non configuré (Orange Money : adaptateur à ajouter)');
    const row: Record<string, unknown> = { user_id: user.id, kind, method };
    let amount = 0;
    // Le montant est TOUJOURS relu en base, jamais pris depuis le navigateur
    if (kind === 'booking') {
      const { data: b } = await db.from('bookings').select('id,price,status,client_id').eq('id', ref).single();
      if (!b || b.client_id !== user.id || b.status !== 'accepted') throw new Error('Réservation non payable');
      amount = b.price; row.booking_id = b.id;
    } else {
      const { data: me } = await db.from('profiles').select('role').eq('id', user.id).single();
      if (!me) throw new Error('Profil introuvable');
      if (kind === 'subscription') {
        const { data: pl } = await db.from('subscription_plans').select('code,price_fcfa,audience').eq('code', ref).eq('active', true).single();
        if (!pl || pl.price_fcfa <= 0) throw new Error('Formule invalide');
        if ((pl.audience === 'employer') !== (me.role === 'client')) throw new Error('Formule non adaptée à votre compte');
        amount = pl.price_fcfa; row.plan_code = pl.code;
      } else if (kind === 'job_sponsor') {
        const { data: j } = await db.from('job_offers').select('id,employer_id,status').eq('id', ref).single();
        if (!j || j.employer_id !== user.id || j.status !== 'open') throw new Error('Offre non sponsorisable');
        const { data: s } = await db.from('platform_settings').select('value').eq('key', 'job_sponsor_week_price').single();
        amount = Number(s?.value); row.job_offer_id = j.id;
      } else if (kind === 'sponsor') {
        if (me.role !== 'provider') throw new Error('Réservé aux candidats');
        const { data: s } = await db.from('platform_settings').select('value').eq('key', 'sponsor_week_price').single();
        amount = Number(s?.value);
      } else throw new Error('Paiement invalide');
    }
    row.amount = amount;
    const { data: pay, error } = await db.from('payments').insert(row).select('id').single();
    if (error) throw error;
    const r = await fetch('https://api.wave.com/v1/checkout/sessions', {
      method: 'POST', headers: { Authorization: `Bearer ${Deno.env.get('WAVE_API_KEY')}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ amount: String(amount), currency: 'XOF', client_reference: pay.id,
        success_url: `${Deno.env.get('PUBLIC_URL')}/#paid`, error_url: `${Deno.env.get('PUBLIC_URL')}/#error` }) });
    const w = await r.json();
    if (!r.ok) { await db.from('payments').update({ status: 'failed' }).eq('id', pay.id); throw new Error('Wave indisponible'); }
    await db.from('payments').update({ external_ref: w.id }).eq('id', pay.id);
    return json({ url: w.wave_launch_url, payment_id: pay.id });
  } catch (e) { return json({ error: (e as Error).message }, 400); }
});
