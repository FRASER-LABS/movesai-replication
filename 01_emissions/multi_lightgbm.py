# Copied from the MOVESAI model repository: lightGBM_demo/multi_lightgbm.py
# at commit d2b849c (emissions files unchanged since 2229689). Only paths, imports and
# comments were edited for this folder; see PROVENANCE.csv and 01_emissions/tests/.
import numpy as np
import pandas as pd
from sklearn.base import BaseEstimator
import lightgbm as lgb
from typing import Dict, List, Union, Optional
import json
import os
import joblib

class MultiLightGBM(BaseEstimator):
    """
    A wrapper class for LightGBM that trains separate models for each unique value in a specified categorical column.
    
    Parameters
    ----------
    categorical_columns : Dict[str, int]
        Dictionary mapping categorical column names to their number of unique values
    split_column : str
        The categorical column name to split models by
    params : Dict[str, Dict], optional
        Dictionary of LightGBM parameters for each model. If not provided, a default set of parameters
        will be used for all models.
    """
    
    def __init__(
        self,
        categorical_columns: Dict[str, int],
        split_column: str,
        split_unique_values: List[str],
        params: Optional[Dict[str, Dict]] = None
    ):
        self.categorical_columns = categorical_columns
        self.split_column = split_column
        self.default_params = {
            'boosting_type': "gbdt",
            'num_leaves': 31, 
            'learning_rate': 0.1, 
            'n_estimators': 500, 
            'device': "cpu",
            'max_depth': -1,
            'max_bin': 3400,
            'verbose': 1,
        }

        assert split_column in categorical_columns.keys(), \
            f"Split column '{split_column}' not found in categorical_columns"

        # Dict of all categorical columns and their number of unique values
        self.categorical_columns = categorical_columns 

        # List of all categorical columns (excluding the split column)
        self.categorical_inputs = [col for col in categorical_columns.keys() if col != split_column] 

        # List of unique values in the split column
        self.split_unique_values = split_unique_values

        # If params is not provided, use default params for all models
        # self.params is a dictionary of dictionaries, with the keys being the categorical inputs (excluding the split column) and the values being the parameters for each model
        if params is None:
            self.params = dict(zip(split_unique_values, [self.default_params] * int(self.categorical_columns[split_column])))
        else:
            assert len(params.keys()) == len(self.split_unique_values), \
                f"Number of parameter sets ({len(params)}) must match number of unique values in {split_column}"
            self.params = params
            
        self.models = {}
        self.feature_names = None
        
    def fit(self, 
            X: pd.DataFrame, 
            y: pd.Series, 
            X_val: Optional[pd.DataFrame] = None, 
            y_val: Optional[pd.Series] = None,
            early_stopping_rounds: Optional[int] = 100) -> 'MultiLightGBM':
        """
        Fit separate LightGBM models for each unique value in the split column.
        
        Parameters
        ----------
        X : pd.DataFrame
            Training features
        y : pd.Series
            Target values
            
        Returns
        -------
        self : MultiLightGBM
            Returns self for method chaining
        """
        # Validate that split column exists in X
        assert self.split_column in X.columns, \
            f"Split column '{self.split_column}' not found in input features"
            
        # Store feature names
        self.feature_names = X.columns.tolist()
        
        # Train separate model for each unique value in split column
        for value in X[self.split_column].unique():
            # Filter data for this value
            mask = X[self.split_column] == value
            X_subset = X[mask]
            y_subset = y[mask]
            
            # Create and train model
            model = lgb.LGBMRegressor(**self.params[value])
            if X_val is not None and y_val is not None:
                val_mask = X_val[self.split_column] == value
                X_val_subset = X_val[val_mask]
                y_val_subset = y_val[val_mask]
                if not X_val_subset.empty:
                    model.fit(X_subset,
                              y_subset,
                              eval_set=[(X_val_subset, y_val_subset)],
                              eval_metric='RMSE',
                              callbacks=[lgb.early_stopping(stopping_rounds=early_stopping_rounds, verbose=False)])
                else:
                    model.fit(X_subset, y_subset)
            else:
                model.fit(X_subset, y_subset)
            
            # Store model (use str key so predict() lookup matches)
            self.models[str(value)] = model
            
        return self
        
    def predict(self, X: pd.DataFrame) -> np.ndarray:
        """
        Make predictions using the appropriate model for each row based on the split column value.
        
        Parameters
        ----------
        X : pd.DataFrame
            Features to predict on
            
        Returns
        -------
        np.ndarray
            Predictions for all samples
        """
        # Validate that split column exists in X
        assert self.split_column in X.columns, \
            f"Split column '{self.split_column}' not found in input features"
            
        # Initialize predictions array
        predictions = np.zeros(len(X))

        # Make predictions for each unique value in split column
        for value in X[self.split_column].unique():
            # Filter data for this value
            mask = X[self.split_column] == value
            X_subset = X[mask]
            
            # Get predictions from appropriate model
            if str(value) in self.models:
                predictions[mask] = self.models[str(value)].predict(X_subset)
            else:
                raise ValueError(f"No model found for value {value} in {self.split_column}")
                
        return predictions

    def save_model(self, path: str) -> None:
        """
        Save the MultiLightGBM model to disk.
        
        Parameters
        ----------
        path : str
            Directory path where the model will be saved
        """
        # Create directory if it doesn't exist
        os.makedirs(path, exist_ok=True)
        
        # Save model parameters
        model_params = {
            'categorical_columns': self.categorical_columns,
            'split_column': self.split_column,
            'split_unique_values': self.split_unique_values,
            'params': self.params,
            'feature_names': self.feature_names
        }
        
        with open(os.path.join(path, 'model_params.json'), 'w') as f:
            json.dump(model_params, f)
        
        # Save individual LightGBM models
        for value, model in self.models.items():
            model_path = os.path.join(path, f'model_{value}.txt')
            model.booster_.save_model(model_path)
            
    @classmethod
    def load_model(cls, path: str) -> 'MultiLightGBM':
        """
        Load a saved MultiLightGBM model from disk.
        
        Parameters
        ----------
        path : str
            Directory path where the model is saved
            
        Returns
        -------
        MultiLightGBM
            Loaded model instance
        """
        # Load model parameters
        with open(os.path.join(path, 'model_params.json'), 'r') as f:
            model_params = json.load(f)
        
        # Create new instance
        instance = cls(
            categorical_columns=model_params['categorical_columns'],
            split_column=model_params['split_column'],
            split_unique_values=model_params['split_unique_values'],
            params=model_params['params']
        )
        
        # Load feature names
        instance.feature_names = model_params['feature_names']
        
        # Load individual LightGBM models
        instance.models = {}
        # Get all model files in the directory
        model_files = [f for f in os.listdir(path) if f.startswith('model_') and f.endswith('.txt')]
        
        for model_file in model_files:
            # Extract the value from the filename (e.g., 'model_1.txt' -> '1')
            value = model_file.replace('model_', '').replace('.txt', '')
            model_path = os.path.join(path, model_file)
            
            # Create and load the model
            model = lgb.Booster(model_file=model_path)
            regressor = lgb.LGBMRegressor(**instance.params[value])
            regressor._Booster = model
            regressor.fitted_ = True  # Mark the model as fitted
            instance.models[value] = regressor
        
        return instance
