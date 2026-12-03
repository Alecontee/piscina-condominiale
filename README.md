# Piscina Condominiale

Il sito della piscina del condominio: qualità dell'acqua, orari, meteo, avvisi, manutenzione, elenco condomini, tessere con QR e controllo degli ingressi.

- **Sito**: pagina statica (`index.html`) pubblicata con GitHub Pages.
- **Archivio e accessi**: Supabase (database Postgres con regole di accesso, login via email).
- **Meteo**: il sito legge le previsioni dal vivo da Open-Meteo (gratuito, senza chiavi), ogni volta che viene aperto e poi ogni 30 minuti. Località: la città di ogni piscina (Milano per la piscina 1).

## Più piscine

Il sito gestisce più piscine, ognuna con i propri dati (misure dell'acqua, ingressi, avvisi e guasti, manutenzione, bagnini, condomini, acquisti, orari, regolamento, foto, limiti e meteo).

- **Amministratori e operatori**: dopo l'accesso vedono la home **«Scegli la piscina»** con il riquadro **«Da controllare»** (acqua fuori norma, guasti aperti, interventi in ritardo, piscine da configurare) e un bollino «Tutto ok» / «Attenzione» su ogni piscina. Gli amministratori vedono tutte le piscine, gli operatori solo quelle assegnate. Dentro l'app, «Cambia piscina» sotto il nome riporta alla scelta.
- **Condomini**: entrano direttamente nella loro piscina.
- **Amministrazione → Piscine**: crea e modifica le piscine (nome, indirizzo, città per il meteo), archivia quelle non più usate e assegna gli operatori.
- **Impostazioni → Persone invitate** mostra le persone della piscina scelta; chi viene invitato lì entra in quella piscina.

## Chi vede cosa

| Ruolo | Accesso |
|---|---|
| Condomino | Solo la Home, più le tessere della propria famiglia |
| Operatore | Solo le piscine assegnate: Ingressi, Manutenzione (misure dell'acqua e prodotti), Manutenzione straordinaria (riparazioni e lavori delle ditte), Avvisi e guasti; consulta Bagnini (turni e mansioni) e Condomini senza modificarli |
| Amministratore | Tutte le piscine e tutto, in più Acquisti, Info piscina (nome, foto, orari, regolamento, contatti), Piscine (creare, modificare, assegnare operatori) e Impostazioni (persone invitate, regole d'ingresso, limiti dell'acqua) |

## Sezioni del sito

- **Home** – per tutti; ai condomini compare solo questa.
- **Ogni giorno**: Ingressi, Manutenzione (ordinaria: misure dell'acqua), Manutenzione straordinaria (interventi da fare, in corso e completati, con ditta e costi), Avvisi e guasti. Segnalando un guasto si può creare subito l'intervento da fare.
- **Organizzazione**: Bagnini (turni e mansioni), Condomini.
- **Amministrazione**: Acquisti, Info piscina, Piscine, Impostazioni.

Sul telefono la barra in basso tiene Home, Ingressi, Manutenzione e Avvisi; il resto è in «Altro». La Manutenzione straordinaria è in «Altro» (indirizzo `#straordinaria`). I vecchi indirizzi (`#bacheca`, `#turni`, `#riservata`, `#ordinaria`) portano alla sezione nuova.

Entra solo chi è nell'elenco **Impostazioni → Persone invitate**. L'accesso avviene con un link o un codice ricevuto via email, senza password.

## Installazione

1. **Supabase**: crea un progetto (regione Central EU). In *SQL Editor* esegui `supabase/installa.sql` (contiene tutto), oppure in ordine `supabase/schema.sql`, `supabase/turni-riservata.sql`, `supabase/dati-iniziali.sql` e `supabase/multi-piscina.sql`. Poi aggiungi il primo amministratore:
   ```sql
   insert into public.utenti (email, nome, ruolo) values ('tua@email.it', 'Il tuo nome', 'admin');
   ```
2. **Accesso via email** (*Authentication*):
   - *URL Configuration*: Site URL = indirizzo del sito (`https://alecontee.github.io/piscina-condominiale/`), e lo stesso indirizzo in *Redirect URLs*.
   - *Emails → Templates*: per **Magic Link** e **Confirm signup** usa il testo di `supabase/email-accesso.html` (oggetto: «Il tuo codice per la piscina»). Il sito chiede il codice, non usa il link.
   - *Emails → SMTP Settings*: configura un servizio di invio (es. Brevo o Resend). Senza, Supabase manda email solo ai membri del progetto.
3. **Configurazione del sito**: in `config.js` inserisci Project URL e chiave pubblica (anon / publishable).
4. **GitHub Pages**: *Settings → Pages → Deploy from a branch → main / (root)*.

## File

- `index.html` – il sito
- `config.js` – collegamento a Supabase
- `supabase/schema.sql` – tabelle, regole di accesso, funzioni
- `supabase/turni-riservata.sql` – turni e mansioni dei bagnini, acquisti riservati agli amministratori
- `supabase/multi-piscina.sql` – più piscine: tabelle `piscine` e `utenti_piscine`, colonna `piscina_id` su tutti i dati (i dati esistenti diventano la «piscina 1»), regole di accesso per piscina. Se si riesegue `schema.sql` o `turni-riservata.sql`, va rieseguito anche questo file.
- `supabase/installa.sql` – tutti i file sopra in uno, per un progetto nuovo
- `supabase/email-accesso.html` – testo dell'email di accesso
- `informativa.html` – bozza dell'informativa privacy
- `logo.svg` – logo (palazzina con piscina); `icon.svg`, `icon-scura.svg` e `icon-notte.svg` – icona chiara, scura e notturna (finestre gialle); `icon-180.png`, `icon-512.png` – icone per iPhone e Android
