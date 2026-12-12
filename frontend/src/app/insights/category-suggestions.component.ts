import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { RouterModule } from '@angular/router';
import {
  CategorySuggestion,
  CategorySuggestionService,
  CategorySuggestionStatus
} from './category-suggestion.service';

@Component({
  selector: 'app-category-suggestions',
  standalone: true,
  imports: [CommonModule, RouterModule],
  templateUrl: './category-suggestions.component.html',
  styleUrls: ['./category-suggestions.component.css']
})
export class CategorySuggestionsComponent implements OnInit {
  suggestions: CategorySuggestion[] = [];
  status: CategorySuggestionStatus = 'active';
  loading = true;
  error = '';
  success = '';
  disclaimer = '';
  private loadRequestId = 0;

  constructor(private readonly suggestionService: CategorySuggestionService) {}

  ngOnInit(): void { this.load(); }

  load(): void {
    const requestedStatus = this.status;
    const requestId = ++this.loadRequestId;
    this.loading = true;
    this.error = '';
    this.suggestionService.list(requestedStatus).subscribe({
      next: result => {
        if (requestId !== this.loadRequestId || requestedStatus !== this.status) return;
        this.suggestions = result.items;
        this.disclaimer = result.disclaimer;
        this.loading = false;
      },
      error: error => {
        if (requestId !== this.loadRequestId || requestedStatus !== this.status) return;
        this.error = error.error?.message ?? 'Category suggestions could not be loaded.';
        this.loading = false;
      }
    });
  }

  selectStatus(status: CategorySuggestionStatus): void {
    this.status = status;
    this.success = '';
    this.load();
  }

  accept(suggestion: CategorySuggestion): void {
    suggestion.saving = true;
    this.error = '';
    this.success = '';
    this.suggestionService.accept(suggestion.transactionId, suggestion.categoryId).subscribe({
      next: () => {
        suggestion.saving = false;
        this.success = suggestion.merchantName + ' was categorized as ' + suggestion.categoryName + '.';
        this.load();
      },
      error: error => {
        suggestion.saving = false;
        this.error = error.error?.message ?? 'The suggestion changed or could not be accepted. Refresh and review it again.';
      }
    });
  }

  updateStatus(suggestion: CategorySuggestion, status: CategorySuggestionStatus): void {
    suggestion.saving = true;
    this.error = '';
    this.success = '';
    this.suggestionService.setStatus(suggestion.transactionId, status).subscribe({
      next: () => {
        suggestion.saving = false;
        this.success = status === 'dismissed'
          ? suggestion.merchantName + ' was hidden.'
          : suggestion.merchantName + ' was restored.';
        this.load();
      },
      error: error => {
        suggestion.saving = false;
        this.error = error.error?.message ?? 'The suggestion preference could not be saved.';
      }
    });
  }

  confidence(value: number): string {
    return Math.round(Number(value) * 100) + '% of your matching history';
  }
}
