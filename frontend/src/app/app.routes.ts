import { Routes } from '@angular/router';
import { LoginComponent } from './auth/login/login.component';
import { RegisterComponent } from './auth/register/register.component';
import { ForgotPasswordComponent } from './auth/forgot-password/forgot-password.component';
import { UpdatePasswordComponent } from './auth/update-password/update-password.component';
import { EmailConfirmedComponent } from './auth/email-confirmed/email-confirmed.component';
import { OnboardingComponent } from './onboarding/onboarding.component';
import { authGuard } from './auth/auth.guard';
import { familyGuard } from './auth/family.guard';
import { MainLayoutComponent } from './ui/main-layout/main-layout.component';

export const routes: Routes = [
    { path: 'login', component: LoginComponent },
    { path: 'register', component: RegisterComponent },
    { path: 'forgot-password', component: ForgotPasswordComponent },
    { path: 'update-password', component: UpdatePasswordComponent },
    { path: 'email-confirmed', component: EmailConfirmedComponent },
    { path: 'onboarding', canActivate: [authGuard], component: OnboardingComponent },
    {
        path: 'privacy',
        component: MainLayoutComponent,
        canActivate: [authGuard],
        children: [
            { path: '', loadComponent: () => import('./privacy/privacy.component').then(m => m.PrivacyComponent) }
        ]
    },

    {
        path: '',
        component: MainLayoutComponent,
        canActivate: [authGuard, familyGuard],
        children: [
            { path: 'dashboard', loadComponent: () => import('./dashboard/dashboard.component').then(m => m.DashboardComponent) },
            { path: 'connections', loadComponent: () => import('./connections/connections.component').then(m => m.ConnectionsComponent) },
            { path: 'transactions', loadComponent: () => import('./transactions/financehub-transactions.component').then(m => m.FinanceHubTransactionsComponent) },
            { path: 'rules', loadComponent: () => import('./categorization-rules/categorization-rules.component').then(m => m.CategorizationRulesComponent) },
            { path: 'matches', loadComponent: () => import('./matches/financehub-matches.component').then(m => m.FinanceHubMatchesComponent) },
            { path: 'insights', loadComponent: () => import('./insights/recurring-insights.component').then(m => m.RecurringInsightsComponent) },
            { path: 'insights/anomalies', loadComponent: () => import('./insights/anomaly-insights.component').then(m => m.AnomalyInsightsComponent) },
            { path: 'insights/categories', loadComponent: () => import('./insights/category-suggestions.component').then(m => m.CategorySuggestionsComponent) },
            { path: 'budgets', loadComponent: () => import('./budgets/budgets-view/budgets-view.component').then(m => m.BudgetsViewComponent) },
            { path: 'finance', loadComponent: () => import('./finance/finance-view/finance-view.component').then(m => m.FinanceViewComponent) },
            { path: 'family', loadComponent: () => import('./family/family-view/family-view.component').then(m => m.FamilyViewComponent) },
            { path: '', redirectTo: 'dashboard', pathMatch: 'full' }
        ]
    },

    { path: '**', redirectTo: '/dashboard' }
];
