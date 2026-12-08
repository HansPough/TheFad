/** USERS — staff accounts. Owner: Decembrano. */
import * as db from '../../db.js';
import { flash } from '../../flash.js';
import { renderPage } from '../../render.js';
import { isoDate, parseTimestamp } from '../../time.js';
import { urlFor } from '../../urls.js';
import { ValidationError } from '../../utils.js';
import { roleRequired } from '../shared/auth.js';

function readText(value, label, max, { required = true } = {}) {
  const text = String(value ?? '').trim();
  if (!text && required) throw new ValidationError(`${label} is required.`);
  if (text.length > max) throw new ValidationError(`${label} cannot be longer than ${max} characters.`);
  return text;
}

function readHireDate(value) {
  const text = String(value ?? '').trim();
  if (!text) return null;
  const parsed = parseTimestamp(text);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(text) || !parsed || isoDate(parsed) !== text) {
    throw new ValidationError('Enter a valid start date.');
  }
  return text;
}

function readStaff(body, editing) {
  const username = readText(body.username, 'Username', 50);
  if (username.length < 3) throw new ValidationError('Username must be at least 3 characters.');
  const firstName = readText(body.first_name, 'First name', 50);
  const middleName = readText(body.middle_name, 'Middle name', 50, { required: false }) || null;
  const lastName = readText(body.last_name, 'Last name', 50);
  const email = readText(body.email, 'Email', 255);
  if (!email.includes('@')) throw new ValidationError('Enter a valid email address.');
  const userType = String(body.user_type || '').trim();
  if (!['CA', 'AD'].includes(userType)) throw new ValidationError('Choose Cashier or Manager.');
  const station = readText(body.station, 'Station', 50, { required: false }) || null;
  const hiredOn = readHireDate(body.hired_on);
  const password = editing ? null : String(body.password || '');
  if (!editing && password.length < 8) throw new ValidationError('Temporary password must be at least 8 characters.');
  return { username, first_name: firstName, middle_name: middleName, last_name: lastName, email, user_type: userType, station, hired_on: hiredOn, password };
}

const DEFAULT_STATIONS = ['Counter 1', 'Counter 2', 'Online Orders', 'Stockroom'];

async function stationChoices() {
  const seen = new Set(DEFAULT_STATIONS);
  try {
    const staff = await db.callFunction('fn_list_staff');
    for (const person of staff) {
      const value = String(person.station || '').trim();
      if (value) seen.add(value);
    }
  } catch { /* fall back to defaults if DB lookup fails */ }
  return [...seen];
}

async function staffForm(req, res, person, editing, userId, status = 200) {
  return renderPage(req, res, 'admin/staff_form.html', {
    editing,
    user_id: userId,
    person,
    stations: await stationChoices(),
  }, status);
}

export default function register(router) {
  router.get('/admin/staff', 'admin_staff.index', roleRequired('AD'), async (req, res) => {
    const q = String(req.query.q || '').trim();
    const needle = q.toLowerCase();
    const role = ['CA', 'AD'].includes(req.query.role) ? req.query.role : '';
    const status = ['active', 'inactive'].includes(req.query.status) ? req.query.status : '';
    const stations = await stationChoices();
    const station = stations.includes(req.query.station) ? req.query.station : '';
    let staff = [];
    let total = 0;
    try {
      staff = await db.callFunction('fn_list_staff');
      total = staff.length;
      staff = staff.filter((person) => {
        const haystack = [
          person.first_name, person.last_name, person.username, person.email,
          person.user_type === 'AD' ? 'Manager' : 'Cashier',
        ].map((value) => String(value ?? '').toLowerCase()).join(' ');
        const active = Boolean(person.is_active);
        return (!needle || haystack.includes(needle))
          && (!role || person.user_type === role)
          && (!status || active === (status === 'active'))
          && (!station || String(person.station || '').trim() === station);
      });
    } catch (error) {
      flash(req, 'error', error.message);
    }
    return renderPage(req, res, 'admin/staff.html', { staff, q, role, status, station, stations, total });
  });

  router.get('/admin/staff/new', 'admin_staff.new', roleRequired('AD'), (req, res) => (
    staffForm(req, res, {}, false, null)
  ));

  router.post('/admin/staff/new', 'admin_staff.new', roleRequired('AD'), async (req, res) => {
    let values;
    try {
      values = readStaff(req.body, false);
    } catch (error) {
      flash(req, 'error', error.message);
      return staffForm(req, res, req.body, false, null, 400);
    }
    try {
      const created = await db.callProcedure(
        'sp_create_staff',
        values.username,
        values.password,
        values.first_name,
        values.middle_name,
        values.last_name,
        values.user_type,
        values.email,
        values.station,
        values.hired_on,
        null,
      );
      flash(req, 'success', 'Staff account added.');
      return res.redirect(urlFor('admin_staff.index'));
    } catch (error) {
      flash(req, 'error', error.message);
      return staffForm(req, res, req.body, false, null, 400);
    }
  });

  router.get('/admin/staff/:user_id(\\d+)/edit', 'admin_staff.edit', roleRequired('AD'), async (req, res) => {
    const userId = Number(req.params.user_id);
    let person = null;
    try {
      person = await db.callFunctionOne('fn_get_staff', userId);
    } catch (error) {
      flash(req, 'error', error.message);
      return res.redirect(urlFor('admin_staff.index'));
    }
    if (!person) {
      flash(req, 'error', 'That staff member does not exist.');
      return res.redirect(urlFor('admin_staff.index'));
    }
    person.middle_name = await db.middleName(userId);
    return staffForm(req, res, person, true, userId);
  });

  router.post('/admin/staff/:user_id(\\d+)/edit', 'admin_staff.edit', roleRequired('AD'), async (req, res) => {
    const userId = Number(req.params.user_id);
    let values;
    try {
      values = readStaff(req.body, true);
    } catch (error) {
      flash(req, 'error', error.message);
      return staffForm(req, res, req.body, true, userId, 400);
    }
    try {
      const person = await db.callFunctionOne('fn_get_staff', userId);
      if (!person) throw new ValidationError('That staff member does not exist.');
      const rename = values.username !== person.username;
      if (rename && await db.usernameTaken(userId, values.username)) {
        throw new ValidationError('That username is already in use.');
      }
      await db.callProcedure(
        'sp_update_staff',
        userId,
        values.first_name,
        values.middle_name,
        values.last_name,
        values.user_type,
        values.email,
        values.station,
        values.hired_on,
      );
      if (rename) await db.updateUsername(userId, values.username);
      if (userId === req.session.user_id) {
        req.session.username = values.username;
        req.session.display_name = `${values.first_name} ${values.last_name}`.trim();
      }
      flash(req, 'success', 'Staff account updated.');
      return res.redirect(urlFor('admin_staff.index'));
    } catch (error) {
      flash(req, 'error', error.message);
      return staffForm(req, res, req.body, true, userId, 400);
    }
  });

  router.post('/admin/staff/:user_id(\\d+)/active', 'admin_staff.set_active', roleRequired('AD'), async (req, res) => {
    const userId = Number(req.params.user_id);
    const raw = String(req.body.active ?? '');
    if (raw !== '0' && raw !== '1') {
      flash(req, 'error', 'Choose whether the account should be active.');
      return res.redirect(urlFor('admin_staff.index'));
    }
    const active = raw === '1';
    if (!active && userId === req.session.user_id) {
      flash(req, 'error', 'You cannot deactivate your own account.');
      return res.redirect(urlFor('admin_staff.index'));
    }
    try {
      await db.callProcedure('sp_set_staff_active', userId, active);
      flash(req, 'success', active ? 'Account reactivated.' : 'Account deactivated.');
    } catch (error) {
      flash(req, 'error', error.message);
    }
    return res.redirect(urlFor('admin_staff.index'));
  });
}
