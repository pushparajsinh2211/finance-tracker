import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { CategoryService } from '../categories/category.service';
import { CategorySelectComponent } from '../ui/category-select/category-select.component';
import {
  CategorizationRule,
  CategorizationRuleMatch,
  CategorizationRuleService,
  RuleAccountOption,
  RuleField,
  RuleOperator,
  RulePreview
} from './categorization-rule.service';

interface CategoryOption {
  id: string;
  name: string;
  color: string;
}

@Component({
  selector: 'app-categorization-rules',
  standalone: true,
  imports: [CommonModule, FormsModule, CategorySelectComponent],
  templateUrl: './categorization-rules.component.html',
  styleUrls: ['./categorization-rules.component.css']
})
export class CategorizationRulesComponent implements OnInit {
  rules: CategorizationRule[] = [];
  accounts: RuleAccountOption[] = [];
  categories: CategoryOption[] = [];
  preview?: RulePreview;

  name = '';
  field: RuleField = 'merchant';
  operator: RuleOperator = 'contains';
  value = '';
  categoryId = '';
  applyExisting = true;

  loading = true;
  previewing = false;
  saving = false;
  error = '';
  success = '';

  constructor(
    private readonly rulesService: CategorizationRuleService,
    private readonly categoryService: CategoryService
  ) {}

  ngOnInit(): void {
    this.categoryService.getCategories().subscribe({
      next: categories => this.categories = categories,
      error: () => this.error = 'Categories could not be loaded.'
    });
    this.loadRules();
  }

  loadRules(): void {
    this.loading = true;
    this.rulesService.list().subscribe({
      next: result => {
        this.rules = result.items;
        this.accounts = result.accounts;
        this.loading = false;
      },
      error: error => {
        this.error = error.error?.message ?? 'Categorization rules could not be loaded.';
        this.loading = false;
      }
    });
  }

  fieldChanged(): void {
    this.value = '';
    this.preview = undefined;
    this.operator = this.field === 'amount' || this.field === 'account'
      ? 'equals'
      : 'contains';
  }

  previewRule(): void {
    const match = this.currentMatch();
    if (!this.formIsValid(match)) {
      return;
    }
    this.previewing = true;
    this.error = '';
    this.success = '';
    this.rulesService.preview(match).subscribe({
      next: result => {
        this.preview = result;
        this.previewing = false;
      },
      error: error => {
        this.error = error.error?.message ?? 'The rule preview could not be generated.';
        this.previewing = false;
      }
    });
  }

  createRule(): void {
    const match = this.currentMatch();
    if (!this.formIsValid(match) || !this.name.trim() || !this.categoryId) {
      this.error = 'Enter a name, match value, and category before saving.';
      return;
    }
    this.saving = true;
    this.error = '';
    this.success = '';
    this.rulesService.create(
      this.name.trim(),
      match,
      this.categoryId,
      this.applyExisting
    ).subscribe({
      next: result => {
        this.success = 'Rule created. ' + result.application.updatedCount +
          ' existing transaction' +
          (result.application.updatedCount === 1 ? '' : 's') + ' updated.';
        this.name = '';
        this.value = '';
        this.categoryId = '';
        this.preview = undefined;
        this.saving = false;
        this.loadRules();
      },
      error: error => {
        this.error = error.error?.message ?? 'The rule could not be created.';
        this.saving = false;
      }
    });
  }

  setEnabled(rule: CategorizationRule, enabled: boolean): void {
    rule.saving = true;
    this.rulesService.setEnabled(rule.id, enabled).subscribe({
      next: () => {
        rule.enabled = enabled;
        rule.saving = false;
        this.success = enabled ? 'Rule enabled.' : 'Rule disabled.';
      },
      error: error => {
        rule.saving = false;
        this.error = error.error?.message ?? 'The rule state could not be changed.';
      }
    });
  }

  applyRule(rule: CategorizationRule): void {
    rule.saving = true;
    this.rulesService.apply(rule.id).subscribe({
      next: result => {
        rule.saving = false;
        this.success = result.updatedCount + ' transaction' +
          (result.updatedCount === 1 ? '' : 's') + ' categorized. ' +
          result.skippedUserCount + ' user categorization' +
          (result.skippedUserCount === 1 ? ' was' : 's were') + ' preserved.';
        this.loadRules();
      },
      error: error => {
        rule.saving = false;
        this.error = error.error?.message ?? 'The rule could not be applied.';
      }
    });
  }

  deleteRule(rule: CategorizationRule): void {
    if (!window.confirm('Delete "' + rule.name + '"? Existing categories will be kept.')) {
      return;
    }
    rule.saving = true;
    this.rulesService.delete(rule.id).subscribe({
      next: () => {
        this.rules = this.rules.filter(item => item.id !== rule.id);
        this.success = 'Rule deleted. Existing transaction categories were kept.';
      },
      error: error => {
        rule.saving = false;
        this.error = error.error?.message ?? 'The rule could not be deleted.';
      }
    });
  }

  matchLabel(rule: CategorizationRule): string {
    if (rule.match.field === 'account') {
      const account = this.accounts.find(item => item.id === rule.match.value);
      return 'Account equals ' + (account?.name ?? 'selected account');
    }
    return this.fieldLabel(rule.match.field) + ' ' +
      rule.match.operator + ' "' + rule.match.value + '"';
  }

  fieldLabel(field: RuleField): string {
    const labels: Record<RuleField, string> = {
      merchant: 'Merchant',
      narration: 'Narration',
      upi_handle: 'UPI handle',
      amount: 'Amount',
      account: 'Account'
    };
    return labels[field];
  }

  private currentMatch(): CategorizationRuleMatch {
    return {
      field: this.field,
      operator: this.operator,
      value: this.value.trim()
    };
  }

  private formIsValid(match: CategorizationRuleMatch): boolean {
    if (!match.value) {
      this.error = 'Enter or choose a match value.';
      return false;
    }
    if (match.field === 'amount' && (Number.isNaN(Number(match.value)) || Number(match.value) < 0)) {
      this.error = 'Enter a valid non-negative amount.';
      return false;
    }
    return true;
  }
}
