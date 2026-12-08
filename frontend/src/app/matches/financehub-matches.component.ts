import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  FinanceHubMatch,
  FinanceHubMatchService,
  MatchStatus,
  MatchedTransaction
} from './financehub-match.service';

@Component({
  selector: 'app-financehub-matches',
  standalone: true,
  imports: [CommonModule, FormsModule],
  templateUrl: './financehub-matches.component.html',
  styleUrls: ['./financehub-matches.component.css']
})
export class FinanceHubMatchesComponent implements OnInit {
  matches: FinanceHubMatch[] = [];
  status: MatchStatus = 'suggested';
  page = 1;
  totalPages = 0;
  totalCount = 0;
  suggestedCount = 0;
  confirmedCount = 0;
  rejectedCount = 0;
  loading = true;
  refreshing = false;
  error = '';
  success = '';

  constructor(private readonly matchService: FinanceHubMatchService) {}

  ngOnInit(): void {
    this.loadMatches();
  }

  loadMatches(resetPage = false): void {
    if (resetPage) this.page = 1;
    this.loading = true;
    this.error = '';
    this.matchService.list(this.status, this.page).subscribe({
      next: result => {
        this.matches = result.items;
        this.page = result.page;
        this.totalPages = result.totalPages;
        this.totalCount = result.totalCount;
        this.suggestedCount = result.suggestedCount;
        this.confirmedCount = result.confirmedCount;
        this.rejectedCount = result.rejectedCount;
        this.loading = false;
      },
      error: error => {
        this.error = error.error?.message ?? 'Transaction matches could not be loaded.';
        this.loading = false;
      }
    });
  }

  refreshSuggestions(): void {
    this.refreshing = true;
    this.error = '';
    this.success = '';
    this.matchService.refresh().subscribe({
      next: result => {
        this.refreshing = false;
        this.success = result.createdCount
          ? result.createdCount + ' new suggestion' + (result.createdCount === 1 ? '' : 's') + ' found.'
          : 'Suggestions are up to date.';
        this.status = 'suggested';
        this.loadMatches(true);
      },
      error: error => {
        this.refreshing = false;
        this.error = error.error?.message ?? 'Suggestions could not be refreshed.';
      }
    });
  }

  review(match: FinanceHubMatch, decision: 'confirmed' | 'rejected'): void {
    match.saving = true;
    this.error = '';
    this.success = '';
    this.matchService.review(match.id, decision).subscribe({
      next: result => {
        match.saving = false;
        this.success = decision === 'confirmed'
          ? this.typeLabel(match.matchType) + ' confirmed. Both sides are now excluded from spending.'
          : 'Suggestion rejected. Reporting was not changed.';
        if (result.conflictsRejected) {
          this.success += ' ' + result.conflictsRejected + ' overlapping suggestion' +
            (result.conflictsRejected === 1 ? ' was' : 's were') + ' rejected.';
        }
        this.loadMatches();
      },
      error: error => {
        match.saving = false;
        this.error = error.error?.message ?? 'The match decision could not be saved.';
      }
    });
  }

  typeLabel(type: FinanceHubMatch['matchType']): string {
    return type === 'card_payment' ? 'Card payment' : 'Transfer';
  }

  confidence(score: number): string {
    return Math.round(Number(score) * 100) + '% confidence';
  }

  debitSide(match: FinanceHubMatch): MatchedTransaction {
    return match.transaction.direction === 'debit' ? match.transaction : match.candidate;
  }

  creditSide(match: FinanceHubMatch): MatchedTransaction {
    return match.transaction.direction === 'credit' ? match.transaction : match.candidate;
  }

  previousPage(): void {
    if (this.page > 1) {
      this.page--;
      this.loadMatches();
    }
  }

  nextPage(): void {
    if (this.page < this.totalPages) {
      this.page++;
      this.loadMatches();
    }
  }
}
