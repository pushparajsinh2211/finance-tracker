import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { Router } from '@angular/router';
import {
  ExpenseService,
  UnifiedLedgerEntry,
  UnifiedLedgerResponse
} from '../expenses/expense.service';
import { CategoryService } from '../categories/category.service';
import { ExpenseFormComponent } from '../expenses/expense-form/expense-form.component';
import { CategorySelectComponent } from '../ui/category-select/category-select.component';
import { MonthPickerComponent } from '../ui/month-picker/month-picker.component';

@Component({
  selector: 'app-dashboard',
  standalone: true,
  imports: [CommonModule, FormsModule, ExpenseFormComponent, CategorySelectComponent, MonthPickerComponent],
  templateUrl: './dashboard.component.html',
  styleUrls: ['./dashboard.component.css']
})
export class DashboardComponent implements OnInit {
  expenses: UnifiedLedgerEntry[] = [];
  categories: any[] = [];

  selectedMonth = '';
  selectedCategoryId = '';

  showExpenseForm = false;
  selectedExpense: UnifiedLedgerEntry | null = null;
  isLoading = true;
  loadError = '';

  totalCount = 0;
  manualCount = 0;
  importedCount = 0;
  reviewCount = 0;
  ledgerTotalSpent = 0;
  ledgerAverageExpense = 0;
  topCategoryId = '';
  limited = false;

  constructor(
    private expenseService: ExpenseService,
    private categoryService: CategoryService,
    private router: Router
  ) {
    const today = new Date();
    this.selectedMonth = `${today.getFullYear()}-${String(today.getMonth() + 1).padStart(2, '0')}`;
  }

  ngOnInit(): void {
    this.loadCategories();
    this.loadExpenses();
  }

  get totalSpent(): number {
    return this.ledgerTotalSpent;
  }

  get averageExpense(): number {
    return this.ledgerAverageExpense;
  }

  get periodLabel(): string {
    if (!this.selectedMonth) return 'All time';
    const [year, month] = this.selectedMonth.split('-').map(Number);
    return new Date(year, month - 1, 1).toLocaleDateString('en-IN', {
      month: 'long',
      year: 'numeric'
    });
  }

  get topCategory(): string {
    return this.topCategoryId
      ? this.getCategoryName(this.topCategoryId)
      : 'No data yet';
  }

  loadCategories(): void {
    this.categoryService.getCategories().subscribe({
      next: categories => this.categories = categories
    });
  }

  loadExpenses(): void {
    this.isLoading = true;
    this.loadError = '';

    const filters: { startDate?: string; endDate?: string; categoryId?: string } = {};
    if (this.selectedMonth) {
      const [year, month] = this.selectedMonth.split('-').map(Number);
      filters.startDate = `${year}-${String(month).padStart(2, '0')}-01`;
      const lastDay = new Date(year, month, 0).getDate();
      filters.endDate = `${year}-${String(month).padStart(2, '0')}-${String(lastDay).padStart(2, '0')}`;
    }

    if (this.selectedCategoryId) {
      filters.categoryId = this.selectedCategoryId;
    }

    this.expenseService.getUnifiedLedger(filters).subscribe({
      next: result => {
        this.applyLedger(result);
        this.isLoading = false;
      },
      error: error => {
        console.error(error);
        this.loadError = error.error?.message ?? 'The spending ledger could not be loaded.';
        this.isLoading = false;
      }
    });
  }

  getCategoryName(id?: string): string {
    if (!id) return 'Uncategorised';
    const category = this.categories.find(item => item.id === id);
    return category ? category.name : 'Uncategorised';
  }

  getCategoryColor(id?: string): string {
    if (!id) return '#64748b';
    const category = this.categories.find(item => item.id === id);
    return category?.color || '#64748b';
  }

  entryAmount(entry: UnifiedLedgerEntry): number {
    return Math.abs(Number(entry.signedAmount ?? entry.amount ?? 0));
  }

  onFilterChange(): void {
    this.loadExpenses();
  }

  openAddForm(): void {
    this.selectedExpense = null;
    this.showExpenseForm = true;
  }

  openReviewQueue(): void {
    void this.router.navigate(['/transactions'], {
      queryParams: { needsReview: 'true' }
    });
  }

  openEditForm(expense: UnifiedLedgerEntry): void {
    if (expense.source === 'imported') {
      void this.router.navigate(['/transactions'], {
        queryParams: {
          needsReview: expense.needsReview ? 'true' : null
        }
      });
      return;
    }

    this.selectedExpense = expense;
    this.showExpenseForm = true;
  }

  onFormSaved(_event: any): void {
    this.showExpenseForm = false;
    this.loadExpenses();
  }

  onFormCancelled(): void {
    this.showExpenseForm = false;
  }

  private applyLedger(result: UnifiedLedgerResponse): void {
    this.expenses = result.items;
    this.totalCount = result.totalCount;
    this.manualCount = result.manualCount;
    this.importedCount = result.importedCount;
    this.reviewCount = result.reviewCount;
    this.ledgerTotalSpent = Number(result.totalSpent || 0);
    this.ledgerAverageExpense = Number(result.averageExpense || 0);
    this.topCategoryId = result.topCategoryId ?? '';
    this.limited = result.limited;
  }
}
