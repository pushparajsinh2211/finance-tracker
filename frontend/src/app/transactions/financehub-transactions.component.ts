import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { ActivatedRoute, Router, RouterLink } from '@angular/router';
import { CategoryService } from '../categories/category.service';
import { CategorySelectComponent } from '../ui/category-select/category-select.component';
import { DatePickerComponent } from '../ui/date-picker/date-picker.component';
import {
  BulkReviewAction,
  FinanceHubAccountOption,
  FinanceHubTransaction,
  FinanceHubTransactionService,
  ImportRun,
  LifecycleCandidate,
  LifecycleRequest,
  TransactionFilters
} from './financehub-transaction.service';

interface CategoryOption {
  id: string;
  name: string;
  color: string;
}

@Component({
  selector: 'app-financehub-transactions',
  standalone: true,
  imports: [CommonModule, FormsModule, RouterLink, CategorySelectComponent, DatePickerComponent],
  templateUrl: './financehub-transactions.component.html',
  styleUrls: ['./financehub-transactions.component.css']
})
export class FinanceHubTransactionsComponent implements OnInit {
  transactions: FinanceHubTransaction[] = [];
  categories: CategoryOption[] = [];
  accounts: FinanceHubAccountOption[] = [];
  paymentRails: string[] = [];
  imports: ImportRun[] = [];

  filters = {
    search: '',
    accountId: '',
    categoryId: '',
    paymentRail: '',
    direction: '',
    reviewState: '',
    fromDate: '',
    toDate: ''
  };

  page = 1;
  pageSize = 25;
  totalCount = 0;
  totalPages = 0;
  reviewCount = 0;
  loading = true;
  importsLoading = true;
  error = '';
  success = '';
  activeImportRunId = '';
  selectedIds = new Set<string>();
  bulkAction: BulkReviewAction | '' = '';
  bulkCategoryId = '';
  bulkSaving = false;
  bulkSummary = '';
  lifecycleTransaction?: FinanceHubTransaction;
  lifecycleCandidates: LifecycleCandidate[] = [];
  lifecycleAction: LifecycleRequest['action'] = 'link_refund';
  lifecycleLinkedId = '';
  lifecycleLender = '';
  lifecycleMonthlyEmi?: number;
  lifecycleTenureMonths?: number;
  lifecycleStartDate = '';
  lifecycleLoading = false;

  constructor(
    private readonly financeHub: FinanceHubTransactionService,
    private readonly categoryService: CategoryService,
    private readonly route: ActivatedRoute,
    private readonly router: Router
  ) {}

  ngOnInit(): void {
    this.activeImportRunId = this.route.snapshot.queryParamMap.get('importRunId') ?? '';
    if (this.route.snapshot.queryParamMap.get('needsReview') === 'true') {
      this.filters.reviewState = 'true';
    }

    this.categoryService.getCategories().subscribe({
      next: categories => this.categories = categories,
      error: () => this.error = 'Categories could not be loaded.'
    });
    this.loadTransactions();
    this.loadImports();
  }

  loadTransactions(resetPage = false): void {
    if (resetPage) {
      this.page = 1;
    }

    this.loading = true;
    this.error = '';
    const request: TransactionFilters = {
      page: this.page,
      pageSize: this.pageSize,
      search: this.filters.search.trim() || undefined,
      accountId: this.filters.accountId || undefined,
      categoryId: this.filters.categoryId || undefined,
      paymentRail: this.filters.paymentRail || undefined,
      direction: this.filters.direction || undefined,
      needsReview: this.filters.reviewState === '' ? undefined : this.filters.reviewState === 'true',
      fromDate: this.filters.fromDate || undefined,
      toDate: this.filters.toDate || undefined,
      importRunId: this.activeImportRunId || undefined
    };

    this.financeHub.getTransactions(request).subscribe({
      next: result => {
        this.selectedIds.clear();
        this.transactions = result.items.map(item => ({
          ...item,
          draftCategoryId: item.categoryId ?? '',
          draftNeedsReview: item.needsReview
        }));
        this.accounts = result.accounts;
        this.paymentRails = result.paymentRails;
        this.page = result.page;
        this.totalCount = result.totalCount;
        this.totalPages = result.totalPages;
        this.reviewCount = result.reviewCount;
        this.loading = false;
      },
      error: error => {
        this.error = error.error?.message ?? 'Imported transactions could not be loaded.';
        this.loading = false;
      }
    });
  }

  loadImports(): void {
    this.importsLoading = true;
    this.financeHub.getImports().subscribe({
      next: result => {
        this.imports = result.items;
        this.importsLoading = false;
      },
      error: () => {
        this.importsLoading = false;
      }
    });
  }

  saveReview(transaction: FinanceHubTransaction): void {
    transaction.saving = true;
    this.error = '';
    this.success = '';

    this.financeHub.reviewTransaction(
      transaction.id,
      transaction.draftCategoryId || null,
      transaction.draftNeedsReview ?? false
    ).subscribe({
      next: updated => {
        const previousNeedsReview = transaction.needsReview;
        Object.assign(transaction, updated);
        transaction.draftCategoryId = transaction.categoryId ?? '';
        transaction.draftNeedsReview = transaction.needsReview;
        transaction.saving = false;

        if (previousNeedsReview !== transaction.needsReview) {
          this.reviewCount = Math.max(
            0,
            this.reviewCount + (transaction.needsReview ? 1 : -1)
          );
        }

        const reviewFilter = this.filters.reviewState;
        const noLongerMatches =
          (reviewFilter === 'true' && !transaction.needsReview) ||
          (reviewFilter === 'false' && transaction.needsReview);
        if (noLongerMatches) {
          this.transactions = this.transactions.filter(item => item.id !== transaction.id);
          this.totalCount = Math.max(0, this.totalCount - 1);
          this.totalPages = this.totalCount === 0
            ? 0
            : Math.ceil(this.totalCount / this.pageSize);
        }

        this.success = 'Transaction review saved.';
      },
      error: error => {
        transaction.saving = false;
        this.error = error.error?.message ?? 'The review could not be saved.';
      }
    });
  }

  toggleSelected(id: string, checked: boolean): void {
    if (checked) {
      this.selectedIds.add(id);
    } else {
      this.selectedIds.delete(id);
    }
  }

  togglePageSelection(checked: boolean): void {
    this.selectedIds.clear();
    if (checked) {
      this.transactions.forEach(transaction => this.selectedIds.add(transaction.id));
    }
  }

  applyBulkAction(): void {
    if (!this.bulkAction || !this.selectedIds.size) {
      this.error = 'Select transactions and a bulk action first.';
      return;
    }
    if (this.bulkAction === 'set_category' && !this.bulkCategoryId) {
      this.error = 'Choose a category before applying it.';
      return;
    }

    this.bulkSaving = true;
    this.error = '';
    this.success = '';
    this.bulkSummary = '';

    this.financeHub.bulkReviewTransactions(
      [...this.selectedIds],
      this.bulkAction,
      this.bulkCategoryId || undefined
    ).subscribe({
      next: result => {
        const label = this.bulkActionLabel(result.action);
        this.bulkSummary =
          label + ' applied to ' + result.updatedCount + ' transaction' +
          (result.updatedCount === 1 ? '' : 's') + '.';
        this.success = this.bulkSummary;
        this.bulkSaving = false;
        this.selectedIds.clear();
        this.bulkAction = '';
        this.bulkCategoryId = '';
        this.loadTransactions();
      },
      error: error => {
        this.bulkSaving = false;
        this.error = error.error?.message ?? 'The selected transactions could not be updated.';
      }
    });
  }

  bulkActionLabel(action: BulkReviewAction): string {
    const labels: Record<BulkReviewAction, string> = {
      set_category: 'Category',
      mark_reviewed: 'Review',
      mark_transfer: 'Transfer classification',
      exclude_spending: 'Spending exclusion',
      include_spending: 'Spending inclusion'
    };
    return labels[action];
  }

  isSelected(id: string): boolean {
    return this.selectedIds.has(id);
  }

  openLifecycle(transaction: FinanceHubTransaction): void {
    this.lifecycleTransaction = transaction;
    this.lifecycleAction = transaction.status === 'pending' ? 'mark_posted' : 'link_refund';
    this.lifecycleLinkedId = '';
    this.lifecycleLender = transaction.accountName;
    this.lifecycleMonthlyEmi = undefined;
    this.lifecycleTenureMonths = undefined;
    this.lifecycleStartDate = transaction.occurredAt.slice(0, 10);
    this.lifecycleCandidates = [];
    this.financeHub.getLifecycleCandidates(transaction.id).subscribe({
      next: result => this.lifecycleCandidates = result.items,
      error: () => this.lifecycleCandidates = []
    });
  }

  closeLifecycle(): void {
    this.lifecycleTransaction = undefined;
  }

  saveLifecycle(): void {
    const transaction = this.lifecycleTransaction;
    if (!transaction) return;

    const request: LifecycleRequest = {
      action: this.lifecycleAction,
      linkedTransactionId: this.lifecycleLinkedId || undefined
    };
    if (this.lifecycleAction === 'convert_emi') {
      request.lenderName = this.lifecycleLender.trim();
      request.monthlyEmi = this.lifecycleMonthlyEmi;
      request.tenureMonths = this.lifecycleTenureMonths;
      request.startDate = this.lifecycleStartDate;
      if (!request.lenderName || !request.monthlyEmi || !request.tenureMonths || !request.startDate) {
        this.error = 'Complete all EMI plan fields.';
        return;
      }
    }
    if (this.lifecycleAction === 'link_refund' && !request.linkedTransactionId) {
      this.error = 'Choose the refund transaction.';
      return;
    }

    this.lifecycleLoading = true;
    this.error = '';
    this.financeHub.updateLifecycle(transaction.id, request).subscribe({
      next: result => {
        this.lifecycleLoading = false;
        this.lifecycleTransaction = undefined;
        this.success = result.action === 'convert_emi'
          ? 'EMI plan created and linked to the imported purchase.'
          : 'Transaction lifecycle updated.';
        this.loadTransactions();
      },
      error: error => {
        this.lifecycleLoading = false;
        this.error = error.error?.message ?? 'The lifecycle update could not be saved.';
      }
    });
  }

  clearImportScope(): void {
    this.activeImportRunId = '';
    this.filters.reviewState = '';
    void this.router.navigate([], {
      relativeTo: this.route,
      queryParams: { importRunId: null, needsReview: null },
      queryParamsHandling: 'merge'
    });
    this.loadTransactions(true);
  }

  resetFilters(): void {
    this.filters = {
      search: '',
      accountId: '',
      categoryId: '',
      paymentRail: '',
      direction: '',
      reviewState: '',
      fromDate: '',
      toDate: ''
    };
    this.loadTransactions(true);
  }

  previousPage(): void {
    if (this.page > 1) {
      this.page--;
      this.loadTransactions();
    }
  }

  nextPage(): void {
    if (this.page < this.totalPages) {
      this.page++;
      this.loadTransactions();
    }
  }

  get selectedCount(): number {
    return this.selectedIds.size;
  }

  get allPageSelected(): boolean {
    return !!this.transactions.length &&
      this.transactions.every(transaction => this.selectedIds.has(transaction.id));
  }

  get importReviewProgress(): number {
    const initialReviewCount = this.activeImport?.reviewCount ?? 0;
    if (!initialReviewCount) {
      return 100;
    }
    return Math.max(
      0,
      Math.min(100, Math.round(((initialReviewCount - this.reviewCount) / initialReviewCount) * 100))
    );
  }

  get activeImport(): ImportRun | undefined {
    return this.imports.find(item => item.id === this.activeImportRunId);
  }

  sourceLabel(value?: string): string {
    return value === 'credit_card' ? 'Credit card' : value === 'bank' ? 'Bank' : value ?? 'Statement';
  }
}
