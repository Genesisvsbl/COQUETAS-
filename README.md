# Coquetas Nails Art · App de reservas

App de agendamiento de Coquetas Nails Art: página de la clienta con historias, reserva en 6 pasos con anticipo,
panel del salón, agenda del equipo y propuesta. Página estática (sin build) publicada en Vercel, con datos en Supabase.

## Archivos
- `index.html`: la app completa.
- `supabase.js` y `591.supabase.js`: librería de Supabase (copia local, versión 2.49.4).
- `supabase.sql`: tablas, permisos y funciones. Se pega completo en Supabase → SQL Editor → Run (se puede correr varias veces).

## Primer uso
1. Correr `supabase.sql` en el proyecto de Supabase.
2. En Supabase → Authentication → Users → Add user: crear la cuenta de la dueña (correo y contraseña, marcando "Auto Confirm User").
3. Entrar a la app → pestaña Salón → iniciar sesión con esa cuenta. La primera cuenta que entra queda como dueña y la app carga los servicios y el equipo de ejemplo.
4. Recomendado: en Authentication → Sign In / Providers, apagar "Allow new users to sign up".

Hecho por 1A Automatización & Aplicación Integral S.A.S.
