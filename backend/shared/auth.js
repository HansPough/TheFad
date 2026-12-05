/**
 * Sign-in, sign-out, the admin PIN page and the login/role gates every staff page uses.
 *
 * PROVIDED AND WORKING — do not rewrite this file. Staff CRUD (USERS) is Decembrano's job
 * in ../decembrano/admin-staff.js.
 */
import { config } from '../../config.js';
import * as db from '../../db.js';
import { flash } from '../../flash.js';
import { renderPage } from '../../render.js';
import { getAccess } from './access.js';

const SIGN_IN_EXEMPT = new Set([
  'attendance.index', 'attendance.clock_in', 'attendance.clock_out', 'attendance.overtime_in',
  'attendance.overtime_out', 'auth.account',
]);

function resetSession(req) {
  // Keep express-session's own `cookie` property so the session can still be saved.
  for (const key of Object.keys(req.session)) {
    if (key !== 'cookie') delete req.session[key];
  }
}

function startSession(req, user) {
  resetSession(req);
  req.session.user_id = user.user_id;
  req.session.username = user.username;
  req.session.user_type = user.user_type;
  const full = `${user.first_name || ''} ${user.last_name || ''}`.trim();
  req.session.display_name = full || user.username;
}

/**
 * Confirms the visitor is signed in and active.
 * Returns true when the request may continue; false when it has already been answered.
 */
export async function checkLogin(req, res) {
  if (!req.session.user_id) {
    flash(req, 'info', 'Sign in to continue.');
    res.redirect(`/login?next=${encodeURIComponent(req.originalUrl)}`);
    return false;
  }
  if (!req.session.username || !req.session.user_type) {        // stale cookie from an older version
    resetSession(req);
    flash(req, 'info', 'Please sign in again.');
    res.redirect(`/login?next=${encodeURIComponent(req.originalUrl)}`);
    return false;
  }
  let access;
  try {
    access = await getAccess(req.session.user_id);
  } catch (error) {
    console.warn('Access verification failed:', error.message);
    renderPage(req, res, 'unavailable.html', {}, 503);
    return false;
  }
  if (!access || !access.active) {
    resetSession(req);
    res.redirect('/login');
    return false;
  }
  if (access.user_type) req.session.user_type = access.user_type;
  if (config.demoMode) access.allowed = true;                  // demo: skip the clock-in gate
  req.staffAccess = access;
  if (!SIGN_IN_EXEMPT.has(req.endpoint) && !access.allowed) {
    flash(req, 'info', 'Clock in to a scheduled shift or approved overtime before using the staff system.');
    res.redirect('/attendance/');
    return false;
  }
  return true;
}

export function loginRequired(req, res, next) {
  return checkLogin(req, res).then((ok) => { if (ok) next(); });
}

export function roleRequired(...roles) {
  return (req, res, next) => checkLogin(req, res).then((ok) => {
    if (!ok) return;
    if (!roles.includes(req.session.user_type)) {
      return renderPage(req, res, 'error.html', {
        code: 403,
        heading: 'You do not have access to this page',
        message: 'This page is for managers. Ask a manager if you need access.',
      }, 403);
    }
    return next();
  });
}

const safeNext = (target) => Boolean(target) && target.startsWith('/') && !target.startsWith('//') && !String(target).includes('\\');

function readUsername(value) {
  const username = String(value || '').trim();
  if (username.length < 3) throw new Error('Username must be at least 3 characters.');
  if (username.length > 50) throw new Error('Username cannot be longer than 50 characters.');
  return username;
}

// Attendance (and its shift gate) is not built in the starter, so sign-in lands on the dashboard.
const HOME = '/dashboard';

export default function register(router) {
  router.get('/staff', 'auth.staff', (req, res) => {
    res.redirect(req.session.user_id ? HOME : '/login');
  });

  router.get('/login', 'auth.login', (req, res) => {
    const next = String(req.query.next || '');
    if (req.session.user_id) return res.redirect(HOME);
    return renderPage(req, res, 'login.html', { next, username: '' });
  });

  router.post('/login', 'auth.login', async (req, res) => {
    const next = String(req.body.next || req.query.next || '');
    const username = String(req.body.username || '').trim();
    const password = String(req.body.password || '');
    if (!username || !password) {
      flash(req, 'error', 'Enter both your username and password.');
      return renderPage(req, res, 'login.html', { next, username }, 400);
    }
    let user;
    try {
      user = await db.callFunctionOne('fn_login_user', username, password);
    } catch (error) {
      console.warn('Sign-in database check failed:', error.message);
      flash(req, 'error', 'Sign-in is temporarily unavailable. Check the database connection and setup, then try again.');
      return renderPage(req, res, 'login.html', { next, username }, 503);
    }
    if (!user) {
      flash(req, 'error', 'Incorrect username or password.');
      return renderPage(req, res, 'login.html', { next, username }, 401);
    }
    startSession(req, user);
    return res.redirect(safeNext(next) ? next : HOME);
  });

  router.post('/logout', 'auth.logout', (req, res) => {
    resetSession(req);
    if (config.devAutoLogin) req.session.devSignedOut = true;
    flash(req, 'success', 'You have been signed out.');
    res.redirect('/login');
  });

  router.get('/account', 'auth.account', loginRequired, async (req, res) => {
    try {
      const profile = await db.callFunctionOne('fn_get_staff', req.session.user_id);
      if (!profile) return renderPage(req, res, 'unavailable.html', {}, 503);
      profile.middle_name = await db.middleName(req.session.user_id);
      return renderPage(req, res, 'account.html', { profile });
    } catch (error) {
      console.warn('Account profile could not be loaded:', error.message);
      return renderPage(req, res, 'unavailable.html', {}, 503);
    }
  });

  router.post('/account', 'auth.account', loginRequired, async (req, res) => {
    let profile = null;
    try {
      profile = await db.callFunctionOne('fn_get_staff', req.session.user_id);
      if (!profile) throw new Error('Your account could not be found. Sign in again.');

      if (String(req.body.action || '') === 'change_password') {
        const current = String(req.body.current_password || '');
        const next = String(req.body.new_password || '');
        if (next.length < 8) throw new Error('New password must be at least 8 characters.');
        if (next !== String(req.body.confirm_password || '')) throw new Error('The new passwords do not match.');
        if (next === current) throw new Error('Choose a password different from your current one.');
        if (!await db.changePassword(req.session.user_id, current, next)) {
          throw new Error('Your current password is incorrect.');
        }
        flash(req, 'success', 'Password updated. Use it the next time you sign in.');
        return res.redirect('/account');
      }

      if (String(req.body.action || '') === 'update_details') {
        const username = readUsername(req.body.username);
        const email = String(req.body.email || '').trim();
        const firstName = String(req.body.first_name || '').trim();
        const middleName = String(req.body.middle_name || '').trim();
        const lastName = String(req.body.last_name || '').trim();
        if (!email || email.length > 255 || !email.includes('@')) {
          throw new Error('Enter a valid email address.');
        }
        if (!firstName || !lastName || firstName.length > 50 || lastName.length > 50
          || middleName.length > 50) {
          throw new Error('Enter a first and last name (up to 50 characters each).');
        }
        if (!await db.updateAccount(profile.user_id, username, email, firstName, middleName, lastName)) {
          throw new Error('That username is already in use.');
        }
        req.session.username = username;
        req.session.display_name = `${firstName} ${lastName}`.trim();
        flash(req, 'success', 'Account updated.');
        return res.redirect('/account');
      }

      if (req.session.user_type !== 'AD') {
        return renderPage(req, res, 'error.html', {
          code: 403, heading: 'You do not have access to this page',
          message: 'This page is for managers. Ask a manager if you need access.',
        }, 403);
      }

      if (String(req.body.action || 'save_pin') !== 'save_pin') throw new Error('Choose an account action and try again.');
      const pin = String(req.body.new_pin || '');
      if (pin !== String(req.body.confirm_pin || '')) throw new Error('The PINs do not match.');
      await db.callProcedure('sp_set_management_pin', req.session.user_id, String(req.body.password || ''), pin);
      flash(req, 'success', 'Approval PIN saved.');
      return res.redirect('/account');
    } catch (error) {
      flash(req, 'error', error.message);
      return renderPage(req, res, 'account.html', { profile }, 400);
    }
  });
}
