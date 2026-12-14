import { expect, Page, Route, test } from '@playwright/test';

const API_BASE = 'http://127.0.0.1:5099/api';
const TEST_TOKEN =
  'eyJhbGciOiJub25lIn0.eyJlbWFpbCI6ImUyZUBleGFtcGxlLnRlc3QifQ.signature';

type ApiState = {
  members: Array<Record<string, unknown>>;
  categories: Array<Record<string, unknown>>;
  expenses: Array<Record<string, unknown>>;
  ledgerEntries?: Array<Record<string, unknown>>;
  notifications: Array<Record<string, unknown>>;
  requests: Array<{ method: string; path: string; body: unknown }>;
  resetStatus?: number;
};

function initialState(overrides: Partial<ApiState> = {}): ApiState {
  return {
    members: [],
    categories: [],
    expenses: [],
    notifications: [],
    requests: [],
    ...overrides
  };
}

async function json(route: Route, status: number, body: unknown): Promise<void> {
  await route.fulfill({
    status,
    contentType: 'application/json',
    headers: {
      'access-control-allow-origin': '*',
      'access-control-allow-headers': 'authorization, content-type'
    },
    body: JSON.stringify(body)
  });
}

async function mockApi(page: Page, state: ApiState): Promise<void> {
  await page.route(`${API_BASE}/**`, async route => {
    const request = route.request();
    const method = request.method();
    const path = new URL(request.url()).pathname;
    const body = request.postData() ? request.postDataJSON() : null;

    if (method === 'OPTIONS') {
      await route.fulfill({
        status: 204,
        headers: {
          'access-control-allow-origin': '*',
          'access-control-allow-methods': 'GET, POST, PATCH, DELETE, OPTIONS',
          'access-control-allow-headers': 'authorization, content-type'
        }
      });
      return;
    }

    state.requests.push({ method, path, body });

    if (method === 'POST' && path === '/api/auth/login') {
      await json(route, 200, { accessToken: TEST_TOKEN });
      return;
    }

    if (method === 'POST' && path === '/api/auth/register') {
      await json(route, 200, {
        requiresEmailConfirmation: true,
        message: 'Check your inbox and confirm your email before signing in.'
      });
      return;
    }

    if (method === 'POST' && path === '/api/auth/reset-password') {
      if (state.resetStatus === 429) {
        await json(route, 429, {
          code: 'email_rate_limited',
          message: 'The email service limit has been reached. Please wait before requesting another reset link.',
          retryAfterSeconds: 60
        });
      } else {
        await json(route, 200, {
          message: 'If an account exists, a reset link has been sent.'
        });
      }
      return;
    }

    if (method === 'GET' && path === '/api/family/members') {
      await json(route, 200, state.members);
      return;
    }

    if (method === 'POST' && path === '/api/family') {
      state.members = [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }];
      await json(route, 200, {
        id: 'family-1',
        name: (body as { name: string }).name,
        inviteCode: 'ABCD1234'
      });
      return;
    }

    if (method === 'POST' && path === '/api/family/join') {
      state.members = [{ id: 'member-1', displayName: 'E2E User', role: 'Member' }];
      await json(route, 200, { joined: true });
      return;
    }

    if (method === 'GET' && path === '/api/categories') {
      await json(route, 200, state.categories);
      return;
    }

    if (method === 'GET' && path === '/api/financehub/ledger') {
      const items = state.ledgerEntries ?? state.expenses.map(expense => ({
        ...expense,
        source: 'manual',
        expenseId: expense['id'],
        signedAmount: Number(expense['amount'] ?? 0),
        direction: 'debit',
        transactionType: 'cash',
        description: expense['note'] || 'Manual expense',
        needsReview: false
      }));
      const totalSpent = items.reduce(
        (total, item) => total + Number(item['signedAmount'] ?? item['amount'] ?? 0),
        0
      );
      const positiveCount = items.filter(
        item => Number(item['signedAmount'] ?? item['amount'] ?? 0) > 0
      ).length;
      await json(route, 200, {
        items,
        totalCount: items.length,
        manualCount: items.filter(item => item['source'] === 'manual').length,
        importedCount: items.filter(item => item['source'] === 'imported').length,
        reviewCount: items.filter(item => item['needsReview']).length,
        totalSpent,
        averageExpense: positiveCount ? totalSpent / positiveCount : 0,
        topCategoryId: items.find(item => item['categoryId'])?.['categoryId'] ?? null,
        limited: false
      });
      return;
    }

    if (method === 'GET' && path === '/api/expenses') {
      await json(route, 200, state.expenses);
      return;
    }

    if (method === 'POST' && path === '/api/expenses') {
      const expense = { id: 'expense-1', ...(body as Record<string, unknown>) };
      state.expenses = [expense, ...state.expenses];
      await json(route, 200, expense);
      return;
    }

    if (method === 'GET' && path === '/api/notifications') {
      await json(route, 200, state.notifications);
      return;
    }

    await json(route, 404, { message: `Unhandled E2E request: ${method} ${path}` });
  });
}

async function authenticate(page: Page): Promise<void> {
  await page.addInitScript(token => localStorage.setItem('token', token), TEST_TOKEN);
}

test('protected pages redirect unauthenticated users to login', async ({ page }) => {
  await mockApi(page, initialState());

  await page.goto('/dashboard');

  await expect(page).toHaveURL(/\/login$/);
  await expect(page.getByRole('heading', { name: 'Welcome Back' })).toBeVisible();
});

test('authentication pages use a split desktop layout and focused mobile layout', async ({ page }) => {
  await mockApi(page, initialState());

  await page.goto('/login');
  await expect(page.locator('.auth-story')).toBeVisible();
  await expect(page.locator('.product-preview')).toBeVisible();
  await expect(page.locator('.mobile-auth-brand')).toBeHidden();
  await expect(page.getByRole('heading', { name: 'Welcome Back' })).toBeVisible();

  await page.setViewportSize({ width: 390, height: 844 });
  await expect(page.locator('.auth-story')).toBeHidden();
  await expect(page.locator('.mobile-auth-brand')).toBeVisible();
  await expect(page.locator('#login-email')).toBeVisible();
  await expect(page.locator('#login-password')).toBeVisible();
});

test('login stores the token and sends a user without a family to onboarding', async ({ page }) => {
  const state = initialState();
  await mockApi(page, state);

  await page.goto('/login');
  await page.locator('input[formcontrolname="email"]').fill('e2e@example.test');
  await page.locator('input[formcontrolname="password"]').fill('correct-horse');
  await page.getByRole('button', { name: 'Log In' }).click();

  await expect(page).toHaveURL(/\/onboarding$/);
  await expect(page.getByRole('heading', { name: 'Get Started' })).toBeVisible();
  await expect.poll(() => page.evaluate(() => localStorage.getItem('token')))
    .toBe(TEST_TOKEN);
  expect(state.requests.some(request =>
    request.method === 'POST' && request.path === '/api/auth/login'
  )).toBeTruthy();
});

test('registration requests the correct confirmation redirect and shows safe feedback', async ({ page }) => {
  const state = initialState();
  await mockApi(page, state);

  await page.goto('/register');
  await page.locator('input[formcontrolname="email"]').fill('new-user@example.test');
  await page.locator('input[formcontrolname="password"]').fill('safe-password');
  await page.getByRole('button', { name: 'Sign Up' }).click();

  await expect(page.getByText('Check your inbox and confirm your email before signing in.')).toBeVisible();
  const request = state.requests.find(item => item.path === '/api/auth/register');
  const requestBody = request?.body as {
    email: string;
    redirectTo: string;
  };
  expect(requestBody.email).toBe('new-user@example.test');
  const redirect = new URL(requestBody.redirectTo);
  expect(redirect.origin).toBe('http://127.0.0.1:4200');
  expect(redirect.pathname).toBe('/email-confirmed');
  expect(redirect.searchParams.get('registration')).toBeTruthy();
});

test('confirmation email tab stays on a terminal verification page', async ({ page }) => {
  await mockApi(page, initialState());

  await page.goto(
    '/email-confirmed?registration=e2e-registration#access_token=temporary&type=signup'
  );

  await expect(page).toHaveURL(
    'http://127.0.0.1:4200/email-confirmed?registration=e2e-registration'
  );
  await expect(page.getByRole('heading', { name: 'Email verified' }))
    .toBeVisible();
  await expect(page.getByText(/You can close this tab/i)).toBeVisible();
});

test('password recovery displays provider throttling and prevents immediate retries', async ({ page }) => {
  const state = initialState({ resetStatus: 429 });
  await mockApi(page, state);

  await page.goto('/forgot-password');
  await page.locator('input[formcontrolname="email"]').fill('e2e@example.test');
  await page.getByRole('button', { name: 'Send Reset Link' }).click();

  await expect(page.getByText(/email service limit has been reached/i)).toBeVisible();
  await expect(page.getByRole('button', { name: /Try again in \d+s/ })).toBeDisabled();
  expect(state.requests.filter(request => request.path === '/api/auth/reset-password')).toHaveLength(1);
});

test('family head can create a family and continue to the dashboard', async ({ page }) => {
  const state = initialState();
  await authenticate(page);
  await mockApi(page, state);

  await page.goto('/onboarding');
  await page.locator('input[formcontrolname="name"]').fill('E2E Family');
  await page.getByRole('button', { name: 'Create & Invite' }).click();

  await expect(page.getByRole('heading', { name: 'Family Created!' })).toBeVisible();
  await expect(page.getByText('ABCD1234')).toBeVisible();
  await page.getByRole('button', { name: 'Continue to Dashboard' }).click();

  await expect(page).toHaveURL(/\/dashboard$/);
  await expect(page.getByRole('heading', { name: 'Every expense, clearly in view.' })).toBeVisible();
});

test('authenticated user can save a recurring cash expense and sign out', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }],
    categories: [{ id: 'category-food', name: 'Food', color: '#22c55e', isArchived: false }]
  });
  await authenticate(page);
  await mockApi(page, state);

  await page.goto('/dashboard');
  await page.getByRole('button', { name: 'Add expense' }).click();
  const dateControl = page.locator('#expense-form-date');
  await dateControl.click();
  await expect(page.getByRole('dialog', { name: 'Choose expense date' })).toBeVisible();
  await page.getByRole('button', { name: 'Today', exact: true }).click();
  await expect(page.getByRole('dialog', { name: 'Choose expense date' })).toBeHidden();

  const categoryControl = page.locator('#expense-form-category');
  await categoryControl.click();
  await expect(page.getByRole('listbox', { name: 'Expense categories' })).toBeVisible();
  await page.getByRole('option', { name: 'Food' }).click();
  await expect(categoryControl).toContainText('Food');
  await page.locator('input[formcontrolname="amount"]').fill('245.50');
  await page.locator('input[formcontrolname="note"]').fill('E2E grocery purchase');
  await page.getByText('Monthly recurring expense', { exact: true }).click();
  await expect(page.locator('#recurringToggle')).toBeChecked();
  await page.getByRole('button', { name: 'Save expense' }).click();

  await expect(page.getByText('E2E grocery purchase')).toBeVisible();
  const createRequest = state.requests.find(request =>
    request.method === 'POST' && request.path === '/api/expenses'
  );
  expect(createRequest?.body).toMatchObject({
    categoryId: 'category-food',
    amount: 245.5,
    note: 'E2E grocery purchase',
    isRecurring: true,
    receiptUrl: null
  });

  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(page).toHaveURL(/\/login$/);
  await expect.poll(() => page.evaluate(() => localStorage.getItem('token'))).toBeNull();
});

test('dashboard month filter is fully clickable and uses the themed month picker', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }]
  });
  await authenticate(page);
  await mockApi(page, state);

  await page.goto('/dashboard');
  const monthFilter = page.locator('#expense-month');
  await expect(monthFilter).toBeVisible();

  // The icon is inside the same full-size button and must open the picker too.
  await monthFilter.locator('.trigger-icon').click();
  const picker = page.getByRole('dialog', { name: 'Filter expenses by month' });
  await expect(picker).toBeVisible();
  await expect(picker.locator('.month-grid')).toBeVisible();

  const selectedYear = await picker.locator('.month-header strong').textContent();
  await picker.getByRole('button', { name: `January ${selectedYear}` }).click();
  await expect(monthFilter).toContainText(`January ${selectedYear}`);
  await expect(picker).toBeHidden();

  await monthFilter.click();
  await picker.getByRole('button', { name: 'All time' }).click();
  await expect(monthFilter).toContainText('All time');
  await expect(page.getByText(/Review All time manual and imported spending/i)).toBeVisible();
});


test('read notifications use the full notification panel width', async ({ page }) => {
  const message = 'Siddharthsinh Parmar joined Test Family!';
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }],
    notifications: [{
      id: 'notification-1',
      message,
      isRead: true,
      createdAt: '2026-11-03T12:00:00Z'
    }]
  });
  await authenticate(page);
  await mockApi(page, state);

  await page.goto('/dashboard');
  await page.getByRole('button', { name: 'Open notifications' }).click();

  const notification = page.locator('.notification-item').filter({ hasText: message });
  await expect(notification).toBeVisible();
  const contentWidth = await notification.locator('div').evaluate(element =>
    element.getBoundingClientRect().width
  );
  expect(contentWidth).toBeGreaterThan(250);
});


test('statement import supports bulk review and shows completion progress', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }],
    categories: [{ id: 'category-food', name: 'Food', color: '#22c55e', isArchived: false }]
  });
  await authenticate(page);
  await mockApi(page, state);

  const importId = '55000000-0000-0000-0000-000000000001';
  const transactionId = '65000000-0000-0000-0000-000000000001';
  const transactionRequests: string[] = [];
  let reviewed = false;

  await page.route(`${API_BASE}/financehub/**`, async route => {
    const request = route.request();
    const url = new URL(request.url());
    const path = url.pathname;
    const method = request.method();

    if (method === 'GET' && path === '/api/financehub/sources') {
      await json(route, 200, [{
        id: 'bank',
        name: 'Bank accounts',
        description: 'Import a statement.',
        availability: 'import_available',
        automatic: false,
        capabilities: ['CSV and PDF']
      }]);
      return;
    }

    if (method === 'POST' && path === '/api/financehub/imports/preview') {
      await json(route, 200, {
        parser: 'generic-csv',
        parserVersion: '2.5.0',
        fileType: 'csv',
        fileChecksum: 'synthetic-checksum',
        transactionCount: 1,
        reviewCount: 1,
        errors: [],
        transactions: [{
          occurredAt: '2026-12-01T04:30:00Z',
          amount: 245.5,
          direction: 'debit',
          narration: 'Synthetic grocery',
          paymentRail: 'UPI',
          transactionType: 'purchase',
          needsReview: true
        }],
        reconciliation: {
          totalDebits: 245.5,
          totalCredits: 0,
          status: 'unavailable',
          message: 'Synthetic preview.'
        },
        usedOcr: false
      });
      return;
    }

    if (method === 'POST' && path === '/api/financehub/imports/commit') {
      await json(route, 200, {
        importId,
        accountId: '75000000-0000-0000-0000-000000000001',
        status: 'completed',
        alreadyImported: false,
        receivedCount: 1,
        importedCount: 1,
        duplicateCount: 0,
        reviewCount: 1,
        reconciliation: {
          totalDebits: 245.5,
          totalCredits: 0,
          status: 'unavailable',
          message: 'Synthetic import.'
        },
        retention: {
          retained: false,
          message: 'The original statement was not retained.'
        }
      });
      return;
    }

    if (method === 'GET' && path === '/api/financehub/transactions') {
      transactionRequests.push(url.search);
      const scoped = url.searchParams.get('importRunId') === importId;
      const reviewOnly = url.searchParams.get('needsReview') === 'true';
      await json(route, 200, {
        items: scoped && reviewOnly && !reviewed ? [{
          id: transactionId,
          occurredAt: '2026-12-01T04:30:00Z',
          accountId: '75000000-0000-0000-0000-000000000001',
          accountName: 'Test bank',
          sourceType: 'bank',
          maskedIdentifier: 'xxxx1234',
          narration: 'Synthetic grocery',
          amount: 245.5,
          currency: 'INR',
          direction: 'debit',
          transactionType: 'purchase',
          status: 'posted',
          paymentRail: 'UPI',
          needsReview: true,
          importRunId: importId
        }] : [],
        page: 1,
        pageSize: 25,
        totalCount: scoped && reviewOnly && !reviewed ? 1 : 0,
        totalPages: scoped && reviewOnly && !reviewed ? 1 : 0,
        reviewCount: scoped && !reviewed ? 1 : 0,
        accounts: [{
          id: '75000000-0000-0000-0000-000000000001',
          name: 'Test bank',
          sourceType: 'bank',
          maskedIdentifier: 'xxxx1234'
        }],
        paymentRails: ['UPI']
      });
      return;
    }

    if (method === 'GET' && path === '/api/financehub/imports') {
      await json(route, 200, {
        items: [{
          id: importId,
          sourceKind: 'csv',
          sourceType: 'bank',
          accountName: 'Test bank',
          status: 'completed',
          receivedCount: 1,
          importedCount: 1,
          duplicateCount: 0,
          reviewCount: 1,
          createdAt: '2026-12-01T04:31:00Z'
        }],
        page: 1,
        pageSize: 10,
        totalCount: 1,
        totalPages: 1
      });
      return;
    }

    if (method === 'POST' && path === '/api/financehub/transactions/bulk-review') {
      reviewed = true;
      await json(route, 200, {
        action: 'mark_reviewed',
        requestedCount: 1,
        updatedCount: 1,
        remainingReviewCount: 0
      });
      return;
    }

    if (method === 'PATCH' && path === `/api/financehub/transactions/${transactionId}/review`) {
      await json(route, 200, {
        id: transactionId,
        categoryId: 'category-food',
        categoryName: 'Food',
        categoryColor: '#22c55e',
        categorySource: 'user',
        needsReview: false,
        updatedAt: '2026-12-01T04:32:00Z'
      });
      return;
    }

    await json(route, 404, { message: `Unhandled FinanceHub request: ${method} ${path}` });
  });

  await page.goto('/connections');
  await page.locator('input[placeholder="Primary bank account"]').fill('Test bank');
  await page.locator('input[type="file"]').setInputFiles({
    name: 'synthetic.csv',
    mimeType: 'text/csv',
    buffer: Buffer.from('Date,Narration,Debit,Credit\\n01/12/2026,Synthetic grocery,245.50,')
  });
  await page.getByRole('button', { name: 'Preview statement' }).click();
  await expect(page.getByText('1 transactions found')).toBeVisible();
  await page.getByRole('button', { name: 'Confirm import' }).click();

  await expect(page).toHaveURL(new RegExp(
    `/transactions\\?importRunId=${importId}&needsReview=true$`
  ));
  await expect(page.getByText('These transactions are already saved.')).toBeVisible();
  await expect(page.getByText('Synthetic grocery')).toBeVisible();
  expect(transactionRequests).toHaveLength(1);
  expect(transactionRequests[0]).toContain(`importRunId=${importId}`);
  expect(transactionRequests[0]).toContain('needsReview=true');

  const filterPanel = page.locator('form.filters');
  await page.locator('#transaction-from-date').click();
  const dateDialog = page.getByRole('dialog', { name: 'Choose transaction start date' });
  await expect(dateDialog).toBeVisible();
  const calendarLayout = await filterPanel.evaluate((panel, dialog) => {
    const panelRect = panel.getBoundingClientRect();
    const dialogRect = (dialog as HTMLElement).getBoundingClientRect();
    return {
      overflow: getComputedStyle(panel).overflow,
      panelBottom: panelRect.bottom,
      dialogBottom: dialogRect.bottom
    };
  }, await dateDialog.elementHandle());
  expect(calendarLayout.overflow).toBe('visible');
  expect(calendarLayout.dialogBottom).toBeGreaterThan(calendarLayout.panelBottom);
  await page.locator('#transaction-from-date').press('Escape');
  await expect(dateDialog).toBeHidden();

  const importedRow = page.locator('tr').filter({ hasText: 'Synthetic grocery' });
  await importedRow.locator('input[type="checkbox"]').first().check();
  await page.getByLabel('Bulk transaction review').locator('select').selectOption('mark_reviewed');
  await page.getByLabel('Bulk transaction review').getByRole('button', { name: 'Apply' }).click();
  await expect(page.getByText('Review applied to 1 transaction.')).toBeVisible();
  await expect(page.getByText('Import review complete')).toBeVisible();
  await expect(importedRow).toBeHidden();
  await expect.poll(() => transactionRequests.length).toBe(2);

  await page.getByRole('button', { name: 'Show all transactions' }).click();
  await expect.poll(() => transactionRequests.length).toBe(3);
  expect(transactionRequests[2]).not.toContain('importRunId');
  expect(transactionRequests[2]).not.toContain('needsReview');
});


test('dashboard includes imported spending without opening the manual expense form', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }],
    categories: [{ id: 'category-food', name: 'Food', color: '#22c55e', isArchived: false }],
    ledgerEntries: [{
      id: 'imported-transaction-1',
      transactionId: 'imported-transaction-1',
      source: 'imported',
      date: new Date().toISOString().slice(0, 10),
      amount: 480,
      signedAmount: 480,
      direction: 'debit',
      transactionType: 'purchase',
      description: 'Imported supermarket purchase',
      categoryId: null,
      categoryName: null,
      categoryColor: null,
      needsReview: true,
      isRecurring: false,
      accountName: 'Primary bank'
    }]
  });
  await authenticate(page);
  await mockApi(page, state);

  await page.goto('/dashboard');

  await expect(page.getByText('Imported supermarket purchase')).toBeVisible();
  await expect(page.getByText('Imported', { exact: true })).toBeVisible();
  await expect(page.getByText('Primary bank')).toBeVisible();
  await expect(page.getByText(/1 imported transaction needs review/i)).toBeVisible();

  await page.getByText('Imported supermarket purchase').click();
  await expect(page).toHaveURL(/\/transactions\?needsReview=true$/);
  await expect(page.getByRole('dialog', { name: 'Expense details' })).toBeHidden();
});


test('categorization rules preview matches and preserve user control', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }],
    categories: [{ id: 'category-food', name: 'Food', color: '#22c55e', isArchived: false }]
  });
  await authenticate(page);
  await mockApi(page, state);

  const rules: Array<Record<string, unknown>> = [];
  await page.route(`${API_BASE}/financehub/categorization-rules**`, async route => {
    const request = route.request();
    const url = new URL(request.url());
    const method = request.method();

    if (method === 'GET') {
      await json(route, 200, {
        items: rules,
        accounts: [{
          id: 'account-1',
          name: 'Primary bank',
          sourceType: 'bank',
          maskedIdentifier: 'xxxx1234'
        }]
      });
      return;
    }

    if (method === 'POST' && url.pathname.endsWith('/preview')) {
      await json(route, 200, {
        totalCount: 2,
        eligibleCount: 1,
        items: [{
          id: 'transaction-1',
          occurredAt: '2026-12-01T04:30:00Z',
          description: 'Swiggy dinner',
          accountName: 'Primary bank',
          amount: 480,
          currency: 'INR',
          direction: 'debit',
          currentCategoryName: 'Personal choice',
          willUpdate: false
        }]
      });
      return;
    }

    if (method === 'POST' && url.pathname === '/api/financehub/categorization-rules') {
      const body = request.postDataJSON() as {
        name: string;
        match: Record<string, string>;
        categoryId: string;
      };
      rules.push({
        id: 'rule-1',
        name: body.name,
        priority: 100,
        enabled: true,
        match: body.match,
        categoryId: body.categoryId,
        categoryName: 'Food',
        categoryColor: '#22c55e',
        matchedCount: 2,
        appliedCount: 1,
        createdAt: '2026-12-06T04:30:00Z',
        updatedAt: '2026-12-06T04:30:00Z'
      });
      await json(route, 200, {
        ...rules[0],
        application: { matchedCount: 2, updatedCount: 1, skippedUserCount: 1 }
      });
      return;
    }

    await json(route, 404, { message: 'Unhandled categorization rule request' });
  });

  await page.goto('/rules');
  await page.getByLabel('Rule name').fill('Swiggy food');
  await page.getByLabel('Match value').fill('swiggy');
  await page.locator('#rule-category').click();
  await page.getByRole('option', { name: 'Food' }).click();

  await page.getByRole('button', { name: 'Preview matches' }).click();
  await expect(page.getByText('2 matches')).toBeVisible();
  await expect(page.getByText('Manual category kept')).toBeVisible();

  await page.getByRole('button', { name: 'Create rule' }).click();
  await expect(page.getByText('Rule created. 1 existing transaction updated.')).toBeVisible();
  await expect(page.getByText('Swiggy food')).toBeVisible();
  await expect(page.getByText('Merchant contains "swiggy"')).toBeVisible();
});


test('transfer matching requires explicit confirmation before changing reporting', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }]
  });
  await authenticate(page);
  await mockApi(page, state);

  let reviewed = false;
  await page.route(`${API_BASE}/financehub/matches**`, async route => {
    const request = route.request();
    const url = new URL(request.url());
    const method = request.method();

    if (method === 'GET') {
      await json(route, 200, {
        items: reviewed ? [] : [{
          id: 'match-1',
          matchType: 'card_payment',
          score: 0.95,
          reasons: ['Exact amount and currency', 'Opposite directions on Bank and Card', '0-day posting difference'],
          status: 'suggested',
          createdAt: '2026-12-08T04:30:00Z',
          transaction: {
            id: 'transaction-1',
            occurredAt: '2026-12-01T04:30:00Z',
            description: 'Credit card payment',
            amount: 5000,
            currency: 'INR',
            direction: 'debit',
            accountId: 'account-bank',
            accountName: 'Salary bank',
            sourceType: 'bank',
            maskedIdentifier: 'xxxx3000'
          },
          candidate: {
            id: 'transaction-2',
            occurredAt: '2026-12-01T06:30:00Z',
            description: 'Payment received',
            amount: 5000,
            currency: 'INR',
            direction: 'credit',
            accountId: 'account-card',
            accountName: 'Rewards card',
            sourceType: 'credit_card',
            maskedIdentifier: 'xxxx4000'
          }
        }],
        page: 1,
        pageSize: 20,
        totalCount: reviewed ? 0 : 1,
        totalPages: reviewed ? 0 : 1,
        suggestedCount: reviewed ? 0 : 1,
        confirmedCount: reviewed ? 1 : 0,
        rejectedCount: 0
      });
      return;
    }

    if (method === 'POST' && url.pathname.endsWith('/match-1/review')) {
      reviewed = true;
      await json(route, 200, {
        id: 'match-1',
        status: 'confirmed',
        matchType: 'card_payment',
        conflictsRejected: 0
      });
      return;
    }

    await json(route, 404, { message: 'Unhandled match request' });
  });

  await page.goto('/matches');
  await expect(page.getByText('95% confidence')).toBeVisible();
  await expect(page.getByText('Salary bank')).toBeVisible();
  await expect(page.getByText('Rewards card')).toBeVisible();
  await page.getByRole('button', { name: 'Confirm match' }).click();
  await expect(page.getByText('Card payment confirmed. Both sides are now excluded from spending.')).toBeVisible();
  await expect(page.getByText('No suggestions need review')).toBeVisible();
});


test('transaction lifecycle converts an imported purchase into a linked EMI plan', async ({ page }) => {
  const state = initialState({ members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }] });
  await authenticate(page);
  await mockApi(page, state);

  await page.route(`${API_BASE}/financehub/**`, async route => {
    const request = route.request();
    const url = new URL(request.url());
    const method = request.method();
    if (method === 'GET' && url.pathname === '/api/financehub/transactions') {
      await json(route, 200, { items: [{
        id:'transaction-life',occurredAt:'2026-12-01T04:30:00Z',accountId:'account-1',accountName:'Rewards card',sourceType:'credit_card',maskedIdentifier:'xxxx6000',narration:'Laptop purchase',amount:12000,currency:'INR',direction:'debit',transactionType:'purchase',status:'posted',needsReview:true
      }],page:1,pageSize:25,totalCount:1,totalPages:1,reviewCount:1,accounts:[],paymentRails:[] }); return;
    }
    if (method === 'GET' && url.pathname.endsWith('/lifecycle-candidates')) {
      await json(route,200,{items:[]}); return;
    }
    if (method === 'GET' && url.pathname === '/api/financehub/imports') {
      await json(route,200,{items:[],page:1,pageSize:10,totalCount:0,totalPages:0}); return;
    }
    if (method === 'POST' && url.pathname.endsWith('/lifecycle')) {
      await json(route,200,{id:'transaction-life',action:'convert_emi',status:'posted',emiId:'emi-1'}); return;
    }
    await json(route,404,{message:'Unhandled lifecycle request'});
  });

  await page.goto('/transactions');
  await page.getByRole('button',{name:'Lifecycle'}).click();
  const lifecycleDialog = page.getByRole('dialog', { name: 'Manage lifecycle' });
  await lifecycleDialog.locator('select').first().selectOption('convert_emi');
  await lifecycleDialog.getByLabel('Lender').fill('Lifecycle Bank');
  await lifecycleDialog.getByLabel('Monthly EMI').fill('2200');
  await lifecycleDialog.getByLabel('Tenure months').fill('6');
  await lifecycleDialog.getByRole('button',{name:'Save lifecycle'}).click();
  await expect(page.getByText('EMI plan created and linked to the imported purchase.')).toBeVisible();
});


test('recurring insights explain evidence and support reversible dismissal', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }]
  });
  let active = true;
  await authenticate(page);
  await mockApi(page, state);

  await page.route(`${API_BASE}/financehub/insights/recurring**`, async route => {
    const request = route.request();
    const method = request.method();
    const path = new URL(request.url()).pathname;

    if (method === 'GET' && path === '/api/financehub/insights/recurring') {
      await json(route, 200, {
        items: active ? [{
          merchantKey: 'stream box',
          merchantName: 'Stream Box',
          cadence: 'monthly',
          occurrenceCount: 3,
          averageAmount: 1000,
          monthlyEquivalent: 1000,
          annualEstimate: 12000,
          firstSeen: '2026-10-07',
          lastSeen: '2026-12-06',
          nextExpected: '2027-01-05',
          confidence: 0.96,
          status: 'active',
          explanation: '3 similar debits, usually 30 days apart; amount variation is 1%.'
        }] : [],
        generatedAt: '2026-12-12T00:00:00Z',
        method: 'deterministic_recurring_pattern_v1',
        disclaimer: 'These are explainable pattern observations, not financial advice or confirmed subscriptions.'
      });
      return;
    }

    if (method === 'POST' && path === '/api/financehub/insights/recurring/status') {
      active = false;
      await json(route, 200, { merchantKey: 'stream box', status: 'dismissed' });
      return;
    }

    await json(route, 404, { message: 'Unhandled recurring insight request' });
  });

  await page.goto('/insights');
  await expect(page.getByRole('heading', { name: 'Recurring payments' })).toBeVisible();
  await expect(page.getByText('Stream Box')).toBeVisible();
  await expect(page.getByText('3 similar debits, usually 30 days apart; amount variation is 1%.')).toBeVisible();
  await expect(page.getByText('₹12,000.00')).toBeVisible();
  await page.getByRole('button', { name: 'Hide insight' }).click();
  await expect(page.getByText('Stream Box was hidden from active insights.')).toBeVisible();
  await expect(page.getByText('No recurring patterns found yet')).toBeVisible();
});


test('anomaly insights explain a merchant baseline and support dismissal', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }]
  });
  let active = true;
  await authenticate(page);
  await mockApi(page, state);

  await page.route(`${API_BASE}/financehub/insights/anomalies**`, async route => {
    const request = route.request();
    const method = request.method();
    const path = new URL(request.url()).pathname;

    if (method === 'GET' && path === '/api/financehub/insights/anomalies') {
      await json(route, 200, {
        items: active ? [{
          transactionId: 'anomaly-transaction',
          merchantKey: 'everyday market',
          merchantName: 'Everyday Market',
          occurredAt: '2026-12-07T04:30:00Z',
          amount: 3000,
          currency: 'INR',
          baselineCount: 5,
          typicalAmount: 1000,
          thresholdAmount: 2000,
          multipleOfTypical: 3,
          confidence: 0.8,
          status: 'active',
          explanation: '3000.00 is 3.0x the typical 1000.00 across 5 earlier similar debits.'
        }] : [],
        generatedAt: '2026-12-12T00:00:00Z',
        method: 'deterministic_merchant_amount_baseline_v1',
        disclaimer: 'Unusual means different from your earlier similar debits. It does not imply fraud or provide financial advice.'
      });
      return;
    }

    if (method === 'POST' && path === '/api/financehub/insights/anomalies/status') {
      active = false;
      await json(route, 200, {
        transactionId: 'anomaly-transaction',
        status: 'dismissed'
      });
      return;
    }

    await json(route, 404, { message: 'Unhandled anomaly insight request' });
  });

  await page.goto('/insights/anomalies');
  await expect(page.getByRole('heading', { name: 'Unusual transaction amounts' })).toBeVisible();
  await expect(page.getByText('Everyday Market')).toBeVisible();
  await expect(page.getByText('3000.00 is 3.0x the typical 1000.00 across 5 earlier similar debits.')).toBeVisible();
  await expect(page.getByText('It does not imply fraud or provide financial advice.', { exact: false })).toBeVisible();
  await page.getByRole('button', { name: 'Hide insight' }).click();
  await expect(page.getByText('Everyday Market was hidden from active insights.')).toBeVisible();
  await expect(page.getByText('No unusual amounts found')).toBeVisible();
});


test('insight status tabs ignore a slower superseded response', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }]
  });
  await authenticate(page);
  await mockApi(page, state);

  await page.route(`${API_BASE}/financehub/insights/anomalies**`, async route => {
    const url = new URL(route.request().url());
    if (route.request().method() !== 'GET') {
      await json(route, 404, {});
      return;
    }

    const status = url.searchParams.get('status');
    if (status === 'active') {
      await new Promise(resolve => setTimeout(resolve, 250));
      await json(route, 200, {
        items: [{
          transactionId: 'active-late',
          merchantKey: 'late active',
          merchantName: 'Late Active Result',
          occurredAt: '2026-12-07T04:30:00Z',
          amount: 3000,
          currency: 'INR',
          baselineCount: 5,
          typicalAmount: 1000,
          thresholdAmount: 2000,
          multipleOfTypical: 3,
          confidence: 0.8,
          status: 'active',
          explanation: 'Late active result.'
        }],
        disclaimer: 'Observation only.'
      });
      return;
    }

    await json(route, 200, {
      items: [{
        transactionId: 'hidden-fast',
        merchantKey: 'hidden fast',
        merchantName: 'Hidden Fast Result',
        occurredAt: '2026-12-06T04:30:00Z',
        amount: 2500,
        currency: 'INR',
        baselineCount: 5,
        typicalAmount: 900,
        thresholdAmount: 1800,
        multipleOfTypical: 2.78,
        confidence: 0.78,
        status: 'dismissed',
        explanation: 'Hidden result.'
      }],
      disclaimer: 'Observation only.'
    });
  });

  await page.goto('/insights/anomalies');
  await page.getByRole('button', { name: 'Hidden' }).click();
  await expect(page.getByText('Hidden Fast Result')).toBeVisible();
  await page.waitForTimeout(350);
  await expect(page.getByText('Hidden Fast Result')).toBeVisible();
  await expect(page.getByText('Late Active Result')).not.toBeVisible();
  await expect(page.getByRole('button', { name: 'Restore insight' })).toBeVisible();
});

test('category suggestions explain evidence and require explicit acceptance', async ({ page }) => {
  const state = initialState({
    members: [{ id: 'member-1', displayName: 'E2E User', role: 'Head' }]
  });
  let active = true;
  let acceptedCategoryId = '';
  await authenticate(page);
  await mockApi(page, state);

  await page.route(`${API_BASE}/financehub/insights/categories**`, async route => {
    const request = route.request();
    const method = request.method();
    const path = new URL(request.url()).pathname;

    if (method === 'GET' && path === '/api/financehub/insights/categories') {
      await json(route, 200, {
        items: active ? [{
          transactionId: 'category-transaction',
          merchantName: 'Fresh Mart',
          occurredAt: '2026-12-10T04:30:00Z',
          amount: 1250,
          currency: 'INR',
          categoryId: 'category-groceries',
          categoryName: 'Groceries',
          categoryColor: '#22c55e',
          evidenceCount: 3,
          totalEvidenceCount: 3,
          confidence: 1,
          status: 'active',
          explanation: '3 of 3 earlier confirmed Fresh Mart transactions used Groceries.'
        }] : [],
        generatedAt: '2026-12-12T00:00:00Z',
        method: 'confirmed_merchant_category_history_v1',
        disclaimer: 'Suggestions use only categories you previously confirmed. Nothing is changed until you accept.'
      });
      return;
    }

    if (method === 'POST' && path === '/api/financehub/insights/categories/accept') {
      acceptedCategoryId = (request.postDataJSON() as { categoryId: string }).categoryId;
      active = false;
      await json(route, 200, {
        transactionId: 'category-transaction',
        categoryId: 'category-groceries',
        categoryName: 'Groceries',
        categorySource: 'suggestion',
        needsReview: false
      });
      return;
    }

    await json(route, 404, { message: 'Unhandled category suggestion request' });
  });

  await page.goto('/insights/categories');
  await expect(page.getByRole('heading', { name: 'Category suggestions' })).toBeVisible();
  await expect(page.getByText('3 of 3 earlier confirmed Fresh Mart transactions used Groceries.')).toBeVisible();
  await expect(page.getByText('Nothing is changed until you accept.', { exact: false })).toBeVisible();
  await page.getByRole('button', { name: 'Accept category' }).click();
  await expect(page.getByText('Fresh Mart was categorized as Groceries.')).toBeVisible();
  await expect(page.getByText('No category suggestions yet')).toBeVisible();
  expect(acceptedCategoryId).toBe('category-groceries');
});
