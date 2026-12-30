// Servicio de correo de la app de charlas (Supabase Edge Function "correo", sin verificación de JWT: valida sus propias claves).
// POST /correo            con x-clave: envía lo pendiente. Lo llama el reloj de la base cada minuto.
// POST /correo/evento     lo llama Resend cuando un correo se entrega o rebota (firma Svix).
import { manejar } from './correo.js';
Deno.serve((req) => manejar(req, Deno.env.toObject()));
