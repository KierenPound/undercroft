/**
 * Tiny PostgREST client, deliberately dependency-free so the Worker needs no
 * npm install. The service-role key stays server-side.
 * @module lib/supabase
 */
import { ApiError } from './http.js';

export class Db {
  /** @param {{SUPABASE_URL?: string, SUPABASE_SERVICE_ROLE_KEY?: string}} env */
  constructor(env) {
    if (!env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
      throw new ApiError(500, 'Supabase is not configured on the server.');
    }
    this.base = env.SUPABASE_URL.replace(/\/+$/, '') + '/rest/v1';
    this.key = env.SUPABASE_SERVICE_ROLE_KEY;
  }

  /**
   * @param {string} method
   * @param {string} path
   * @param {{body?: unknown, prefer?: string}} [opts]
   * @returns {Promise<any>}
   */
  async request(method, path, opts = {}) {
    const headers = {
      apikey: this.key,
      Authorization: `Bearer ${this.key}`,
      'Content-Type': 'application/json'
    };
    if (opts.prefer) headers.Prefer = opts.prefer;
    const res = await fetch(`${this.base}${path}`, {
      method,
      headers,
      body: opts.body === undefined ? undefined : JSON.stringify(opts.body)
    });
    const text = await res.text();
    if (!res.ok) {
      throw new ApiError(502, `Supabase ${method} ${path} → ${res.status}: ${text.slice(0, 300)}`);
    }
    return text ? JSON.parse(text) : null;
  }

  /**
   * @param {string} token
   * @returns {Promise<any|null>}
   */
  async projectByToken(token) {
    const rows = await this.request(
      'GET',
      `/energy_projects?token=eq.${encodeURIComponent(token)}&select=*&limit=1`
    );
    return rows?.[0] ?? null;
  }

  /**
   * @param {string} id
   * @returns {Promise<any|null>}
   */
  async projectById(id) {
    const rows = await this.request(
      'GET',
      `/energy_projects?id=eq.${encodeURIComponent(id)}&select=*&limit=1`
    );
    return rows?.[0] ?? null;
  }

  /** @returns {Promise<any[]>} */
  async listProjects() {
    return await this.request(
      'GET',
      '/energy_projects?select=id,token,customer_name,providers,settings,created_at,last_used_at,revoked_at&order=created_at.desc'
    );
  }

  /**
   * @param {object} row
   * @returns {Promise<any>}
   */
  async createProject(row) {
    const rows = await this.request('POST', '/energy_projects', {
      body: row,
      prefer: 'return=representation'
    });
    return rows?.[0] ?? null;
  }

  /**
   * @param {string} id
   * @param {object} patch
   * @returns {Promise<any|null>}
   */
  async updateProject(id, patch) {
    const rows = await this.request(
      'PATCH',
      `/energy_projects?id=eq.${encodeURIComponent(id)}`,
      { body: patch, prefer: 'return=representation' }
    );
    return rows?.[0] ?? null;
  }

  /**
   * Append one battery snapshot to `energy_samples`.
   * @param {object} row
   * @returns {Promise<any|null>}
   */
  async insertSample(row) {
    const rows = await this.request('POST', '/energy_samples', {
      body: row,
      prefer: 'return=representation'
    });
    return rows?.[0] ?? null;
  }

  /** @param {string} id */
  async touchProject(id) {
    await this.request('PATCH', `/energy_projects?id=eq.${encodeURIComponent(id)}`, {
      body: { last_used_at: new Date().toISOString() }
    });
  }
}
